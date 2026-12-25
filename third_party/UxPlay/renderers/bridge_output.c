/*
 * CastDock bridge output
 *
 * Copyright (C) 2026 CastDock contributors
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, write to the Free Software Foundation,
 * Inc., 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301  USA
 */

/*
 * Wire format (big-endian), shared with AirPlayBridgeProtocol.swift:
 *   u32 magic "MDUX" (0x4D445558), u16 version (1), u16 type, u16 flags (0),
 *   u16 reserved (0), u64 sequence, u32 payloadLength, payload bytes.
 */

#include "bridge_output.h"

#include <errno.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define BRIDGE_MAGIC 0x4D445558u
#define BRIDGE_VERSION 1u
#define BRIDGE_HEADER_SIZE 24u
#define BRIDGE_MAX_PAYLOAD (32u * 1024u * 1024u)
#define BRIDGE_MAX_VIDEO_FRAME (BRIDGE_MAX_PAYLOAD - 13u) /* i64 pts + u8 flag + u32 len */
#define BRIDGE_EXTRADATA_LIMIT (64u * 1024u)

enum {
    MSG_HELLO = 1,
    MSG_STATE = 2,
    MSG_VIDEO_CONFIG = 3,
    MSG_VIDEO_FRAME = 4,
    MSG_AUDIO_CONFIG = 5,
    MSG_AUDIO_PCM = 6,
    MSG_CLIENT_IDENTITY = 7,
    MSG_HEARTBEAT = 8,
    MSG_LOG = 9,
};

typedef struct byte_buffer_s {
    uint8_t *data;
    size_t len;
    size_t cap;
    bool failed;
} byte_buffer_t;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static volatile bool g_enabled = false;
static volatile bool g_stopping = false;
static int g_listen_fd = -1;
static int g_client_fd = -1;
static char g_socket_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
static uint64_t g_sequence = 0;

static bridge_phase_t g_phase = BRIDGE_PHASE_IDLE;
static char *g_phase_detail = NULL;

static bool g_has_identity = false;
static char *g_client_name = NULL;
static char *g_client_device_id = NULL;

static bool g_has_video_config = false;
static bridge_video_codec_t g_video_codec = BRIDGE_VIDEO_H264;
static uint32_t g_video_width = 0;
static uint32_t g_video_height = 0;
static uint8_t *g_video_extradata = NULL;
static uint32_t g_video_extradata_len = 0;

static bool g_has_audio_config = false;
static uint32_t g_audio_sample_rate = 0;
static uint16_t g_audio_channels = 0;
static uint16_t g_audio_bits_per_sample = 0;

static bool g_streaming_notified = false;

/* ------------------------------------------------------------------------- */
/* Small buffers                                                             */
/* ------------------------------------------------------------------------- */

static void buf_init(byte_buffer_t *b)
{
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
    b->failed = false;
}

static void buf_free(byte_buffer_t *b)
{
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
    b->failed = false;
}

static bool buf_reserve(byte_buffer_t *b, size_t extra)
{
    if (b->failed) {
        return false;
    }
    if (b->len + extra <= b->cap) {
        return true;
    }
    size_t new_cap = b->cap ? b->cap : 256;
    while (new_cap < b->len + extra) {
        if (new_cap > (size_t)BRIDGE_MAX_PAYLOAD + BRIDGE_HEADER_SIZE) {
            b->failed = true;
            return false;
        }
        new_cap *= 2;
    }
    uint8_t *grown = (uint8_t *)realloc(b->data, new_cap);
    if (!grown) {
        b->failed = true;
        return false;
    }
    b->data = grown;
    b->cap = new_cap;
    return true;
}

static void buf_append(byte_buffer_t *b, const void *data, size_t len)
{
    if (len == 0 || b->failed) {
        return;
    }
    if (!buf_reserve(b, len)) {
        return;
    }
    memcpy(b->data + b->len, data, len);
    b->len += len;
}

static void buf_u8(byte_buffer_t *b, uint8_t v)
{
    buf_append(b, &v, 1);
}

static void buf_u16(byte_buffer_t *b, uint16_t v)
{
    uint8_t bytes[2] = { (uint8_t)(v >> 8), (uint8_t)(v & 0xFF) };
    buf_append(b, bytes, sizeof(bytes));
}

static void buf_u32(byte_buffer_t *b, uint32_t v)
{
    uint8_t bytes[4] = {
        (uint8_t)(v >> 24), (uint8_t)(v >> 16), (uint8_t)(v >> 8), (uint8_t)(v & 0xFF)
    };
    buf_append(b, bytes, sizeof(bytes));
}

static void buf_u64(byte_buffer_t *b, uint64_t v)
{
    for (int shift = 56; shift >= 0; shift -= 8) {
        buf_u8(b, (uint8_t)((v >> shift) & 0xFF));
    }
}

static void buf_i64(byte_buffer_t *b, int64_t v)
{
    buf_u64(b, (uint64_t)v);
}

static void buf_bytes(byte_buffer_t *b, const void *data, uint32_t len)
{
    buf_u32(b, len);
    if (len > 0) {
        buf_append(b, data, len);
    }
}

static void buf_string(byte_buffer_t *b, const char *value)
{
    if (!value) {
        value = "";
    }
    size_t len = strlen(value);
    if (len > BRIDGE_MAX_PAYLOAD) {
        b->failed = true;
        return;
    }
    buf_u32(b, (uint32_t)len);
    buf_append(b, value, len);
}

static void buf_optional_string(byte_buffer_t *b, const char *value)
{
    if (!value) {
        buf_u32(b, 0xFFFFFFFFu);
    } else {
        buf_string(b, value);
    }
}

static char *copy_string(const char *value)
{
    if (!value) {
        return NULL;
    }
    size_t len = strlen(value);
    char *copy = (char *)malloc(len + 1);
    if (!copy) {
        return NULL;
    }
    memcpy(copy, value, len + 1);
    return copy;
}

/* ------------------------------------------------------------------------- */
/* Socket sends (all callers must hold g_lock)                               */
/* ------------------------------------------------------------------------- */

static bool send_all_locked(int fd, const uint8_t *data, size_t len)
{
    size_t offset = 0;
    while (offset < len) {
        ssize_t sent = send(fd, data + offset, len - offset, 0);
        if (sent > 0) {
            offset += (size_t)sent;
            continue;
        }
        if (sent < 0 && errno == EINTR) {
            continue;
        }
        return false;
    }
    return true;
}

static void drop_client_locked(void)
{
    if (g_client_fd >= 0) {
        shutdown(g_client_fd, SHUT_RDWR);
        close(g_client_fd);
        g_client_fd = -1;
    }
    g_streaming_notified = false;
}

static bool send_frame_locked(uint16_t type, const byte_buffer_t *payload)
{
    if (g_client_fd < 0 || payload->failed || payload->len > BRIDGE_MAX_PAYLOAD) {
        return false;
    }

    uint8_t header[BRIDGE_HEADER_SIZE];
    uint32_t magic = BRIDGE_MAGIC;
    uint64_t sequence = ++g_sequence;
    uint32_t payload_len = (uint32_t)payload->len;

    header[0] = (uint8_t)(magic >> 24);
    header[1] = (uint8_t)(magic >> 16);
    header[2] = (uint8_t)(magic >> 8);
    header[3] = (uint8_t)(magic & 0xFF);
    header[4] = (uint8_t)(BRIDGE_VERSION >> 8);
    header[5] = (uint8_t)(BRIDGE_VERSION & 0xFF);
    header[6] = (uint8_t)(type >> 8);
    header[7] = (uint8_t)(type & 0xFF);
    header[8] = 0; /* flags */
    header[9] = 0;
    header[10] = 0; /* reserved */
    header[11] = 0;
    for (int i = 0; i < 8; i++) {
        header[12 + i] = (uint8_t)((sequence >> (56 - i * 8)) & 0xFF);
    }
    header[20] = (uint8_t)(payload_len >> 24);
    header[21] = (uint8_t)(payload_len >> 16);
    header[22] = (uint8_t)(payload_len >> 8);
    header[23] = (uint8_t)(payload_len & 0xFF);

    if (!send_all_locked(g_client_fd, header, sizeof(header)) ||
        (payload->len > 0 && !send_all_locked(g_client_fd, payload->data, payload->len))) {
        drop_client_locked();
        return false;
    }
    return true;
}

static void send_hello_locked(void)
{
    byte_buffer_t payload;
    buf_init(&payload);
    buf_u16(&payload, BRIDGE_VERSION);
    buf_string(&payload, "UxPlay");
    send_frame_locked(MSG_HELLO, &payload);
    buf_free(&payload);
}

static void send_state_locked(void)
{
    byte_buffer_t payload;
    buf_init(&payload);
    buf_u8(&payload, (uint8_t)g_phase);
    buf_string(&payload, g_phase_detail ? g_phase_detail : "");
    send_frame_locked(MSG_STATE, &payload);
    buf_free(&payload);
}

static void send_identity_locked(void)
{
    byte_buffer_t payload;
    buf_init(&payload);
    buf_optional_string(&payload, g_client_name);
    buf_optional_string(&payload, g_client_device_id);
    send_frame_locked(MSG_CLIENT_IDENTITY, &payload);
    buf_free(&payload);
}

static void send_video_config_locked(void)
{
    byte_buffer_t payload;
    buf_init(&payload);
    buf_u32(&payload, g_video_width);
    buf_u32(&payload, g_video_height);
    buf_u8(&payload, (uint8_t)g_video_codec);
    buf_bytes(&payload, g_video_extradata, g_video_extradata_len);
    send_frame_locked(MSG_VIDEO_CONFIG, &payload);
    buf_free(&payload);
}

static void send_audio_config_locked(void)
{
    byte_buffer_t payload;
    buf_init(&payload);
    buf_u32(&payload, g_audio_sample_rate);
    buf_u16(&payload, g_audio_channels);
    buf_u16(&payload, g_audio_bits_per_sample);
    send_frame_locked(MSG_AUDIO_CONFIG, &payload);
    buf_free(&payload);
}

static void replay_cached_locked(void)
{
    send_hello_locked();
    if (g_has_identity) {
        send_identity_locked();
    }
    if (g_has_video_config) {
        send_video_config_locked();
    }
    if (g_has_audio_config) {
        send_audio_config_locked();
    }
    if (g_phase != BRIDGE_PHASE_IDLE) {
        send_state_locked();
    }
}

/* ------------------------------------------------------------------------- */
/* Accept thread                                                             */
/* ------------------------------------------------------------------------- */

static void *accept_thread_main(void *arg)
{
    (void)arg;
    for (;;) {
        int client = accept(g_listen_fd, NULL, NULL);
        if (client < 0) {
            if (errno == EINTR) {
                continue;
            }
            if (g_stopping) {
                break;
            }
            if (errno == EBADF || errno == EINVAL) {
                break;
            }
            continue;
        }

        struct timeval timeout;
        timeout.tv_sec = 2;
        timeout.tv_usec = 0;
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
        int no_sigpipe = 1;
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe));

        pthread_mutex_lock(&g_lock);
        if (g_stopping) {
            pthread_mutex_unlock(&g_lock);
            close(client);
            break;
        }
        drop_client_locked();
        g_client_fd = client;
        replay_cached_locked();
        pthread_mutex_unlock(&g_lock);
    }
    return NULL;
}

/* ------------------------------------------------------------------------- */
/* Public API                                                                */
/* ------------------------------------------------------------------------- */

bool bridge_output_is_enabled(void)
{
    return g_enabled;
}

bool bridge_output_start(const char *socket_path)
{
    if (!socket_path || socket_path[0] == '\0') {
        return false;
    }
    if (strlen(socket_path) >= sizeof(g_socket_path)) {
        fprintf(stderr, "bridge_output: socket path too long (%zu >= %zu): %s\n",
                strlen(socket_path), sizeof(g_socket_path), socket_path);
        return false;
    }

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        perror("bridge_output: socket");
        return false;
    }

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, socket_path, sizeof(addr.sun_path) - 1);

    unlink(socket_path);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        fprintf(stderr, "bridge_output: bind(%s): %s\n", socket_path, strerror(errno));
        close(fd);
        return false;
    }
    chmod(socket_path, S_IRUSR | S_IWUSR);
    if (listen(fd, 4) != 0) {
        fprintf(stderr, "bridge_output: listen(%s): %s\n", socket_path, strerror(errno));
        close(fd);
        unlink(socket_path);
        return false;
    }

    pthread_mutex_lock(&g_lock);
    strncpy(g_socket_path, socket_path, sizeof(g_socket_path) - 1);
    g_socket_path[sizeof(g_socket_path) - 1] = '\0';
    g_listen_fd = fd;
    g_stopping = false;
    g_enabled = true;
    g_phase = BRIDGE_PHASE_ADVERTISING;
    free(g_phase_detail);
    g_phase_detail = copy_string("Waiting for AirPlay client");
    pthread_mutex_unlock(&g_lock);

    pthread_t thread;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    int result = pthread_create(&thread, &attr, accept_thread_main, NULL);
    pthread_attr_destroy(&attr);
    if (result != 0) {
        fprintf(stderr, "bridge_output: pthread_create: %s\n", strerror(result));
        pthread_mutex_lock(&g_lock);
        g_enabled = false;
        g_listen_fd = -1;
        pthread_mutex_unlock(&g_lock);
        close(fd);
        unlink(socket_path);
        return false;
    }
    return true;
}

void bridge_output_stop(void)
{
    pthread_mutex_lock(&g_lock);
    if (!g_enabled) {
        pthread_mutex_unlock(&g_lock);
        return;
    }
    g_stopping = true;
    g_enabled = false;
    int listen_fd = g_listen_fd;
    g_listen_fd = -1;
    drop_client_locked();
    char path[sizeof(g_socket_path)];
    memcpy(path, g_socket_path, sizeof(path));
    pthread_mutex_unlock(&g_lock);

    if (listen_fd >= 0) {
        shutdown(listen_fd, SHUT_RDWR);
        close(listen_fd);
    }
    if (path[0] != '\0') {
        unlink(path);
    }
}

void bridge_output_send_state(bridge_phase_t phase, const char *detail)
{
    pthread_mutex_lock(&g_lock);
    g_phase = phase;
    free(g_phase_detail);
    g_phase_detail = copy_string(detail ? detail : "");
    if (g_enabled) {
        send_state_locked();
    }
    pthread_mutex_unlock(&g_lock);
}

void bridge_output_set_client_identity(const char *name, const char *device_id)
{
    pthread_mutex_lock(&g_lock);
    free(g_client_name);
    free(g_client_device_id);
    g_client_name = copy_string(name);
    g_client_device_id = copy_string(device_id);
    g_has_identity = (name != NULL || device_id != NULL);
    g_streaming_notified = false;
    if (g_enabled && g_has_identity) {
        send_identity_locked();
    }
    pthread_mutex_unlock(&g_lock);
}

void bridge_output_set_video_config(bridge_video_codec_t codec, uint32_t width, uint32_t height)
{
    pthread_mutex_lock(&g_lock);
    g_has_video_config = true;
    g_video_codec = codec;
    g_video_width = width;
    g_video_height = height;
    free(g_video_extradata);
    g_video_extradata = NULL;
    g_video_extradata_len = 0;
    g_streaming_notified = false;
    if (g_enabled) {
        send_video_config_locked();
    }
    pthread_mutex_unlock(&g_lock);
}

void bridge_output_set_audio_config(uint32_t sample_rate, uint16_t channels, uint16_t bits_per_sample)
{
    pthread_mutex_lock(&g_lock);
    g_has_audio_config = true;
    g_audio_sample_rate = sample_rate;
    g_audio_channels = channels;
    g_audio_bits_per_sample = bits_per_sample;
    if (g_enabled) {
        send_audio_config_locked();
    }
    pthread_mutex_unlock(&g_lock);
}

/* Find the next Annex-B start code at or after `from`. Returns index of the
 * first zero byte of the start code, or `len` if none is found. */
static uint32_t find_start_code(const uint8_t *data, uint32_t len, uint32_t from)
{
    for (uint32_t i = from; i + 2 < len; i++) {
        if (data[i] != 0 || data[i + 1] != 0) {
            continue;
        }
        if (data[i + 2] == 1) {
            return i;
        }
        if (i + 3 < len && data[i + 2] == 0 && data[i + 3] == 1) {
            return i;
        }
    }
    return len;
}

static bool append_parameter_set(byte_buffer_t *extra, const uint8_t *data, uint32_t len,
                                 uint32_t nal_start, uint32_t nal_end)
{
    static const uint8_t start_code[4] = { 0, 0, 0, 1 };
    if (nal_end <= nal_start || nal_end > len) {
        return false;
    }
    uint32_t nal_len = nal_end - nal_start;
    if (extra->len + 4 + nal_len > BRIDGE_EXTRADATA_LIMIT) {
        return true;
    }
    buf_append(extra, start_code, sizeof(start_code));
    buf_append(extra, data + nal_start, nal_len);
    return true;
}

/*
 * Scans an Annex-B access unit:
 * - sets *is_keyframe when an IDR/IRAP slice is present
 * - collects VPS/SPS/PPS NALs into *extradata (caller frees)
 * - sets *has_complete_config when SPS and PPS (and for HEVC VPS) were seen
 */
static void scan_access_unit(bridge_video_codec_t codec, const uint8_t *data, uint32_t len,
                             bool *is_keyframe, byte_buffer_t *extradata,
                             bool *has_complete_config)
{
    *is_keyframe = false;
    *has_complete_config = false;
    buf_init(extradata);

    bool has_vps = (codec != BRIDGE_VIDEO_HEVC);
    bool has_sps = false;
    bool has_pps = false;

    uint32_t pos = 0;
    while (pos < len) {
        uint32_t sc = find_start_code(data, len, pos);
        if (sc >= len) {
            break;
        }
        uint32_t nal_start = sc + ((sc + 3 < len && data[sc + 2] == 0 && data[sc + 3] == 1) ? 4 : 3);
        uint32_t next = find_start_code(data, len, nal_start);
        if (nal_start < next && nal_start < len) {
            uint8_t first = data[nal_start];
            if (codec == BRIDGE_VIDEO_H264) {
                uint8_t nal_type = first & 0x1F;
                if (nal_type == 5) {
                    *is_keyframe = true;
                } else if (nal_type == 7) {
                    has_sps = true;
                    append_parameter_set(extradata, data, len, nal_start, next);
                } else if (nal_type == 8) {
                    has_pps = true;
                    append_parameter_set(extradata, data, len, nal_start, next);
                }
            } else {
                uint8_t nal_type = (first >> 1) & 0x3F;
                if (nal_type >= 16 && nal_type <= 21) {
                    *is_keyframe = true;
                } else if (nal_type == 32) {
                    has_vps = true;
                    append_parameter_set(extradata, data, len, nal_start, next);
                } else if (nal_type == 33) {
                    has_sps = true;
                    append_parameter_set(extradata, data, len, nal_start, next);
                } else if (nal_type == 34) {
                    has_pps = true;
                    append_parameter_set(extradata, data, len, nal_start, next);
                }
            }
        }
        pos = next > sc ? next : sc + 1;
    }

    *has_complete_config = !extradata->failed && has_vps && has_sps && has_pps &&
                           extradata->len > 0 && extradata->len <= BRIDGE_EXTRADATA_LIMIT;
}

void bridge_output_send_video_frame(int64_t pts_ns, const uint8_t *data, uint32_t len)
{
    if (!g_enabled || !data || len == 0 || len > BRIDGE_MAX_VIDEO_FRAME) {
        return;
    }

    pthread_mutex_lock(&g_lock);
    bridge_video_codec_t codec = g_video_codec;
    bool need_extradata = (g_video_extradata_len == 0);
    pthread_mutex_unlock(&g_lock);

    bool is_keyframe = false;
    bool has_complete_config = false;
    byte_buffer_t extradata;
    scan_access_unit(codec, data, len, &is_keyframe, &extradata, &has_complete_config);

    pthread_mutex_lock(&g_lock);
    if (!g_enabled) {
        pthread_mutex_unlock(&g_lock);
        buf_free(&extradata);
        return;
    }

    if (need_extradata && has_complete_config) {
        free(g_video_extradata);
        g_video_extradata = extradata.data;
        g_video_extradata_len = (uint32_t)extradata.len;
        extradata.data = NULL;
        extradata.len = 0;
        if (g_has_video_config) {
            send_video_config_locked();
        }
    }
    buf_free(&extradata);

    if (g_client_fd < 0) {
        pthread_mutex_unlock(&g_lock);
        return;
    }

    if (!g_streaming_notified) {
        char detail[256];
        if (g_client_name && g_client_name[0] != '\0') {
            snprintf(detail, sizeof(detail), "Mirroring: %s", g_client_name);
        } else {
            snprintf(detail, sizeof(detail), "Mirroring");
        }
        g_phase = BRIDGE_PHASE_STREAMING;
        free(g_phase_detail);
        g_phase_detail = copy_string(detail);
        g_streaming_notified = true;
        send_state_locked();
    }

    byte_buffer_t payload;
    buf_init(&payload);
    buf_i64(&payload, pts_ns);
    buf_u8(&payload, is_keyframe ? 1 : 0);
    buf_bytes(&payload, data, len);
    if (!payload.failed) {
        send_frame_locked(MSG_VIDEO_FRAME, &payload);
    }
    buf_free(&payload);
    pthread_mutex_unlock(&g_lock);
}

void bridge_output_send_audio_pcm(int64_t pts_ns, const uint8_t *data, uint32_t len)
{
    if (!g_enabled || !data || len == 0) {
        return;
    }
    if ((uint64_t)len + 12u > (uint64_t)BRIDGE_MAX_PAYLOAD) {
        return;
    }
    pthread_mutex_lock(&g_lock);
    if (g_client_fd >= 0) {
        byte_buffer_t payload;
        buf_init(&payload);
        buf_i64(&payload, pts_ns);
        buf_bytes(&payload, data, len);
        if (!payload.failed) {
            send_frame_locked(MSG_AUDIO_PCM, &payload);
        }
        buf_free(&payload);
    }
    pthread_mutex_unlock(&g_lock);
}

void bridge_output_send_log(uint8_t level, const char *message)
{
    if (!g_enabled || !message) {
        return;
    }
    pthread_mutex_lock(&g_lock);
    if (g_client_fd >= 0) {
        byte_buffer_t payload;
        buf_init(&payload);
        buf_u8(&payload, level);
        buf_string(&payload, message);
        if (!payload.failed) {
            send_frame_locked(MSG_LOG, &payload);
        }
        buf_free(&payload);
    }
    pthread_mutex_unlock(&g_lock);
}

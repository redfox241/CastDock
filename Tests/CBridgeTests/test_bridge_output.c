/*
 * Standalone C regression test for the CastDock bridge wire protocol.
 * Build and run with: ./scripts/test-bridge.sh
 */

#include "bridge_output.h"

#include <arpa/inet.h>
#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define CHECK(cond, ...)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__);               \
            fprintf(stderr, __VA_ARGS__);                                      \
            fprintf(stderr, "\n");                                             \
            exit(1);                                                           \
        }                                                                      \
    } while (0)

typedef struct {
    uint8_t *data;
    uint32_t len;
    uint32_t offset;
} payload_reader_t;

typedef struct {
    uint32_t magic;
    uint16_t version;
    uint16_t type;
    uint16_t flags;
    uint16_t reserved;
    uint64_t sequence;
    uint8_t *payload;
    uint32_t payload_length;
} frame_t;

static bool read_exact(int fd, uint8_t *buffer, size_t len)
{
    size_t offset = 0;
    while (offset < len) {
        ssize_t n = recv(fd, buffer + offset, len - offset, 0);
        if (n > 0) {
            offset += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return false;
        }
    }
    return true;
}

static uint16_t be16(const uint8_t *p)
{
    return (uint16_t)((uint16_t)p[0] << 8 | p[1]);
}

static uint32_t be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint64_t be64(const uint8_t *p)
{
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) {
        v = (v << 8) | p[i];
    }
    return v;
}

static void free_frame(frame_t *frame)
{
    free(frame->payload);
    frame->payload = NULL;
    frame->payload_length = 0;
}

static frame_t read_frame(int fd)
{
    uint8_t header[24];
    CHECK(read_exact(fd, header, sizeof(header)), "truncated frame header");
    frame_t frame;
    memset(&frame, 0, sizeof(frame));
    frame.magic = be32(header);
    frame.version = be16(header + 4);
    frame.type = be16(header + 6);
    frame.flags = be16(header + 8);
    frame.reserved = be16(header + 10);
    frame.sequence = be64(header + 12);
    frame.payload_length = be32(header + 20);
    CHECK(frame.magic == 0x4D445558u, "bad magic 0x%08x", frame.magic);
    CHECK(frame.version == 1, "bad version %u", frame.version);
    CHECK(frame.flags == 0 && frame.reserved == 0, "nonzero flags/reserved");
    CHECK(frame.payload_length <= 32u * 1024u * 1024u, "payload too large");
    frame.payload = (uint8_t *)malloc(frame.payload_length ? frame.payload_length : 1);
    CHECK(frame.payload != NULL, "malloc");
    if (frame.payload_length > 0) {
        CHECK(read_exact(fd, frame.payload, frame.payload_length), "truncated payload");
    }
    return frame;
}

static void parse_string(payload_reader_t *r, char *out, size_t out_cap)
{
    CHECK(r->offset + 4 <= r->len, "string length truncated");
    uint32_t len = be32(r->data + r->offset);
    r->offset += 4;
    CHECK(r->offset + len <= r->len, "string bytes truncated");
    CHECK(len + 1 <= out_cap, "string too large for test buffer");
    memcpy(out, r->data + r->offset, len);
    out[len] = '\0';
    r->offset += len;
}

static void parse_optional_string(payload_reader_t *r, char *out, size_t out_cap, bool *is_nil)
{
    CHECK(r->offset + 4 <= r->len, "optional string length truncated");
    uint32_t len = be32(r->data + r->offset);
    r->offset += 4;
    if (len == 0xFFFFFFFFu) {
        *is_nil = true;
        out[0] = '\0';
        return;
    }
    *is_nil = false;
    CHECK(r->offset + len <= r->len, "optional string bytes truncated");
    CHECK(len + 1 <= out_cap, "optional string too large");
    memcpy(out, r->data + r->offset, len);
    out[len] = '\0';
    r->offset += len;
}

static int connect_client(const char *path)
{
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    CHECK(fd >= 0, "client socket failed");
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
    CHECK(connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0, "connect failed: %s", strerror(errno));
    struct timeval tv = { .tv_sec = 3, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    return fd;
}

int main(void)
{
    const char *path = "/tmp/castdock-bridge-test.sock";
    unlink(path);
    CHECK(bridge_output_start(path), "bridge_output_start failed");
    CHECK(bridge_output_is_enabled(), "bridge should be enabled");
    CHECK(access(path, F_OK) == 0, "socket file not created");

    int client = connect_client(path);
    uint64_t previous_sequence = 0;

    frame_t hello = read_frame(client);
    CHECK(hello.type == 1, "expected hello, got %u", hello.type);
    CHECK(hello.sequence > previous_sequence, "sequence must increase");
    previous_sequence = hello.sequence;
    payload_reader_t hr = { .data = hello.payload, .len = hello.payload_length };
    CHECK(hr.len >= 2 && be16(hr.data) == 1, "hello protocol version");
    hr.offset = 2;
    char text[256];
    parse_string(&hr, text, sizeof(text));
    CHECK(strcmp(text, "UxPlay") == 0, "hello engine version: %s", text);
    CHECK(hr.offset == hr.len, "hello trailing bytes");
    free_frame(&hello);

    frame_t state = read_frame(client);
    CHECK(state.type == 2 && state.payload_length >= 1, "expected state");
    CHECK(state.sequence > previous_sequence, "sequence must increase");
    previous_sequence = state.sequence;
    CHECK(state.payload[0] == 2, "expected advertising phase, got %u", state.payload[0]);
    payload_reader_t sr = { .data = state.payload, .len = state.payload_length, .offset = 1 };
    parse_string(&sr, text, sizeof(text));
    CHECK(sr.offset == sr.len, "state trailing bytes");
    free_frame(&state);

    bridge_output_set_client_identity("iPhone-Test", "0xa4d1d2800b68");
    frame_t identity = read_frame(client);
    CHECK(identity.type == 7 && identity.sequence > previous_sequence, "expected identity");
    previous_sequence = identity.sequence;
    payload_reader_t ir = { .data = identity.payload, .len = identity.payload_length };
    bool nil = false;
    parse_optional_string(&ir, text, sizeof(text), &nil);
    CHECK(!nil && strcmp(text, "iPhone-Test") == 0, "identity name");
    char device[128];
    parse_optional_string(&ir, device, sizeof(device), &nil);
    CHECK(!nil && strcmp(device, "0xa4d1d2800b68") == 0, "identity device");
    CHECK(ir.offset == ir.len, "identity trailing bytes");
    free_frame(&identity);

    bridge_output_set_video_config(BRIDGE_VIDEO_H264, 1920, 1080);
    frame_t config = read_frame(client);
    CHECK(config.type == 3 && config.sequence > previous_sequence, "expected videoConfig");
    previous_sequence = config.sequence;
    payload_reader_t vr = { .data = config.payload, .len = config.payload_length };
    CHECK(be32(vr.data) == 1920 && be32(vr.data + 4) == 1080 && vr.data[8] == 0, "video config fields");
    CHECK(be32(vr.data + 9) == 0 && vr.len == 13, "initial videoConfig extradata empty");
    free_frame(&config);

    /* SPS(7), PPS(8), IDR slice(5), and a non-IDR slice(1). */
    static const uint8_t sps[] = { 0x67, 0x42, 0x00, 0x1E, 0xAA };
    static const uint8_t pps[] = { 0x68, 0xCE, 0x3C, 0x80 };
    static const uint8_t idr[] = { 0x65, 0x88, 0x84, 0x21 };
    static const uint8_t pframe[] = { 0x41, 0x9A, 0x11, 0x22 };
    uint8_t keyframe[128];
    uint32_t keyframe_len = 0;
    static const uint8_t sc[4] = { 0, 0, 0, 1 };
    memcpy(keyframe + keyframe_len, sc, 4); keyframe_len += 4;
    memcpy(keyframe + keyframe_len, sps, sizeof(sps)); keyframe_len += sizeof(sps);
    memcpy(keyframe + keyframe_len, sc, 4); keyframe_len += 4;
    memcpy(keyframe + keyframe_len, pps, sizeof(pps)); keyframe_len += sizeof(pps);
    memcpy(keyframe + keyframe_len, sc, 4); keyframe_len += 4;
    memcpy(keyframe + keyframe_len, idr, sizeof(idr)); keyframe_len += sizeof(idr);

    bridge_output_send_video_frame(1000000000LL, keyframe, keyframe_len);

    frame_t updated = read_frame(client);
    CHECK(updated.type == 3 && updated.sequence > previous_sequence, "expected updated videoConfig");
    previous_sequence = updated.sequence;
    uint32_t updated_len = updated.payload_length;
    CHECK(updated_len == 13 + 4 + sizeof(sps) + 4 + sizeof(pps), "extradata length %u", updated_len);
    CHECK(memcmp(updated.payload + 13, sc, 4) == 0, "extradata start code");
    CHECK(memcmp(updated.payload + 17, sps, sizeof(sps)) == 0, "extradata SPS");
    CHECK(memcmp(updated.payload + 17 + sizeof(sps), sc, 4) == 0, "extradata second start code");
    CHECK(memcmp(updated.payload + 21 + sizeof(sps), pps, sizeof(pps)) == 0, "extradata PPS");
    free_frame(&updated);

    frame_t streaming = read_frame(client);
    CHECK(streaming.type == 2 && streaming.payload[0] == 3, "expected streaming state");
    CHECK(streaming.sequence > previous_sequence, "sequence must increase");
    previous_sequence = streaming.sequence;
    free_frame(&streaming);

    frame_t key = read_frame(client);
    CHECK(key.type == 4 && key.sequence > previous_sequence, "expected videoFrame");
    previous_sequence = key.sequence;
    CHECK((int64_t)be64(key.payload) == 1000000000LL, "keyframe pts");
    CHECK(key.payload[8] == 1, "keyframe flag should be set");
    CHECK(be32(key.payload + 9) == keyframe_len, "keyframe length");
    CHECK(memcmp(key.payload + 13, keyframe, keyframe_len) == 0, "keyframe bytes");
    free_frame(&key);

    uint8_t p_packet[16];
    memcpy(p_packet, sc, 4);
    memcpy(p_packet + 4, pframe, sizeof(pframe));
    bridge_output_send_video_frame(2000000000LL, p_packet, 4 + sizeof(pframe));
    frame_t delta = read_frame(client);
    CHECK(delta.type == 4 && delta.payload[8] == 0, "P-frame must not be keyframe");
    CHECK(delta.sequence > previous_sequence, "sequence must increase");
    previous_sequence = delta.sequence;
    free_frame(&delta);

    bridge_output_set_audio_config(44100, 2, 16);
    frame_t audio_config = read_frame(client);
    CHECK(audio_config.type == 5 && audio_config.payload_length == 8, "audioConfig shape");
    CHECK(be32(audio_config.payload) == 44100 && be16(audio_config.payload + 4) == 2 &&
          be16(audio_config.payload + 6) == 16, "audioConfig values");
    CHECK(audio_config.sequence > previous_sequence, "sequence must increase");
    previous_sequence = audio_config.sequence;
    free_frame(&audio_config);

    static const uint8_t pcm[] = { 0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80 };
    bridge_output_send_audio_pcm(1234, pcm, sizeof(pcm));
    frame_t audio = read_frame(client);
    CHECK(audio.type == 6 && audio.sequence > previous_sequence, "expected audioPCM");
    previous_sequence = audio.sequence;
    CHECK((int64_t)be64(audio.payload) == 1234, "audio pts");
    CHECK(be32(audio.payload + 8) == sizeof(pcm), "audio length");
    CHECK(memcmp(audio.payload + 12, pcm, sizeof(pcm)) == 0, "audio bytes");
    free_frame(&audio);

    bridge_output_send_log(2, "bridge connected");
    frame_t log_frame = read_frame(client);
    CHECK(log_frame.type == 9 && log_frame.payload[0] == 2, "expected log");
    payload_reader_t lr = { .data = log_frame.payload, .len = log_frame.payload_length, .offset = 1 };
    parse_string(&lr, text, sizeof(text));
    CHECK(strcmp(text, "bridge connected") == 0, "log text");
    CHECK(lr.offset == lr.len, "log trailing bytes");
    CHECK(log_frame.sequence > previous_sequence, "sequence must increase");
    previous_sequence = log_frame.sequence;
    free_frame(&log_frame);

    /* A newly connected native client must receive cached identity/config/state. */
    close(client);
    client = connect_client(path);
    frame_t cached_hello = read_frame(client);
    CHECK(cached_hello.type == 1, "reconnect hello");
    free_frame(&cached_hello);

    frame_t cached_identity = read_frame(client);
    CHECK(cached_identity.type == 7, "reconnect identity");
    free_frame(&cached_identity);

    frame_t cached_video = read_frame(client);
    CHECK(cached_video.type == 3 && cached_video.payload_length == 13 + 4 + sizeof(sps) + 4 + sizeof(pps),
          "reconnect videoConfig with extradata");
    free_frame(&cached_video);

    frame_t cached_audio = read_frame(client);
    CHECK(cached_audio.type == 5, "reconnect audioConfig");
    free_frame(&cached_audio);

    frame_t cached_state = read_frame(client);
    CHECK(cached_state.type == 2 && cached_state.payload[0] == 3, "reconnect streaming state");
    free_frame(&cached_state);

    close(client);
    bridge_output_stop();
    CHECK(!bridge_output_is_enabled(), "bridge should be disabled after stop");
    CHECK(access(path, F_OK) != 0, "socket file should be unlinked on stop");

    printf("C bridge output tests passed\n");
    return 0;
}

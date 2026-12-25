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

#ifndef BRIDGE_OUTPUT_H
#define BRIDGE_OUTPUT_H

#ifdef __cplusplus
extern "C" {
#endif

#include <stdbool.h>
#include <stdint.h>

/* Keep in sync with SlotPhase / VideoCodec in AirPlayBridgeProtocol.swift. */
typedef enum bridge_phase_e {
    BRIDGE_PHASE_IDLE = 0,
    BRIDGE_PHASE_STARTING = 1,
    BRIDGE_PHASE_ADVERTISING = 2,
    BRIDGE_PHASE_STREAMING = 3,
    BRIDGE_PHASE_STOPPED = 4,
    BRIDGE_PHASE_FAILED = 5,
} bridge_phase_t;

typedef enum bridge_video_codec_e {
    BRIDGE_VIDEO_H264 = 0,
    BRIDGE_VIDEO_HEVC = 1,
} bridge_video_codec_t;

/* Returns true after a successful bridge_output_start(). */
bool bridge_output_is_enabled(void);

/* Creates the listening Unix domain socket and starts the accept thread.
 * Returns false (and leaves the bridge disabled) on failure. */
bool bridge_output_start(const char *socket_path);

/* Closes the socket, joins/stops accepting, and unlinks the socket path. */
void bridge_output_stop(void);

/* Cached status messages are replayed to every newly connected native client. */
void bridge_output_send_state(bridge_phase_t phase, const char *detail);

void bridge_output_set_client_identity(const char *name, const char *device_id);

void bridge_output_set_video_config(bridge_video_codec_t codec, uint32_t width, uint32_t height);

/* Sends one Annex-B access unit. Scans NAL units to mark keyframes and, on the
 * first stream, to extract VPS/SPS/PPS extradata for videoConfig. */
void bridge_output_send_video_frame(int64_t pts_ns, const uint8_t *data, uint32_t len);

void bridge_output_set_audio_config(uint32_t sample_rate, uint16_t channels, uint16_t bits_per_sample);

void bridge_output_send_audio_pcm(int64_t pts_ns, const uint8_t *data, uint32_t len);

void bridge_output_send_log(uint8_t level, const char *message);

#ifdef __cplusplus
}
#endif

#endif /* BRIDGE_OUTPUT_H */

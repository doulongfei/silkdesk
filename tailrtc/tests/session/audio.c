#include "support.h"

static void make_padded_opus(uint8_t *packet, size_t size)
{
    memset(packet, 0, size);
    packet[0] = 0xffu;
    packet[1] = 0x41u;
    size_t padding = size - 4u;
    size_t pos = 2u;
    while (padding > 255u) {
        packet[pos++] = 255u;
        padding -= 255u;
    }
    packet[pos++] = (uint8_t)(padding - 1u);
    packet[pos++] = 0xffu;
    packet[pos] = 0xfeu;
}

typedef struct peer_sctp_ctx_s {
    tailrtc_dtls_t *dtls;
    int msg_count;
    char last_msg[256];
    size_t last_msg_len;
} peer_sctp_ctx_t;

static int peer_sctp_send_cb(void *vctx, const uint8_t *buf, size_t len)
{
    peer_sctp_ctx_t *p = (peer_sctp_ctx_t *)vctx;
    return tailrtc_dtls_write_app_data(p->dtls, buf, len);
}

static void peer_sctp_msg_cb(void *vctx, uint16_t stream_id, uint32_t ppid,
                             const uint8_t *data, size_t len)
{
    (void)stream_id;
    (void)ppid;
    peer_sctp_ctx_t *p = (peer_sctp_ctx_t *)vctx;
    size_t n = len < (sizeof(p->last_msg) - 1u) ? len : (sizeof(p->last_msg) - 1u);
    if (data && n > 0) {
        memcpy(p->last_msg, data, n);
    }
    p->last_msg[n] = '\0';
    p->last_msg_len = len;
    p->msg_count++;
}

/* Drive the real SRTP sender one turn at a time so scheduler jitter cannot
 * decide whether audio gets its turn. No I/O thread races this fixture. */
static void test_audio_video_burst(void)
{
    tailrtc_t *rtc = calloc(1, sizeof(*rtc));
    CHECK(rtc);
    tailrtc_mutex_init(&rtc->stats_lock);
    tailrtc_slab_init(&rtc->tx_slab);
    uint16_t port;
    rtc->sock = make_loopback_udp_sock(&port);
    tailrtc_sock_t peer = make_loopback_udp_sock(&port);
    int buffer = 128 * 1024;
    CHECK(tailrtc_setsockopt(peer, SOL_SOCKET, SO_RCVBUF, &buffer, sizeof(buffer)) == 0);
    struct sockaddr_in addr = {0};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(port);
    memcpy(&rtc->remote_addr, &addr, sizeof(addr));
    rtc->remote_addr_len = sizeof(addr);
    rtc->has_remote_addr = 1;
    rtc->io_rtt_ms = 3.0;
    rtc->bwe.target_bps = 20000000;
    rtc->video_ssrc = 1;
    rtc->audio_ssrc = 2;
    rtc->rtx_ssrc = 3;
    rtc->offer.rtx_pt = 105;
    atomic_store(&rtc->connected, 1);
    atomic_store(&rtc->audio_enabled, 1);
    atomic_store(&rtc->audio_pt, 111);
    tailrtc_srtp_keys_t keys = {0};
    keys.local_key_len = keys.remote_key_len = 30;
    tailrtc_srtp_t *sender = tailrtc_srtp_create(&keys);
    tailrtc_srtp_t *receiver = tailrtc_srtp_create(&keys);
    CHECK(sender && receiver);
    atomic_store(&rtc->srtp, sender);

    for (unsigned i = 0; i < 72; ++i) {
        uint32_t idx;
        uint8_t *pkt = tailrtc_slab_acquire_write(&rtc->tx_slab, &idx);
        CHECK(pkt);
        memset(pkt, 0, 1000);
        pkt[0] = 0x80;
        pkt[1] = 104 | (i == 71 ? 128 : 0);
        pkt[3] = (uint8_t)i;
        pkt[11] = 1;
        tailrtc_slab_commit_write(&rtc->tx_slab, idx, 1000, tailrtc_now_ms());
    }
    rtc->audio_rtp_sender.last_rtp_mono_ms = tailrtc_now_ms();
    CHECK(tailrtc_drain_tx_slab(rtc) == 3);
    CHECK(rtc->pacer_next_wait_us == 50 && rtc->packets_sent == 32);
    CHECK(rtc->frames_transmitted == 0 && rtc->tx_mid_frame);
    uint8_t rx[1500];
    for (int i = 0; i < 32; i++) {
        CHECK(test_poll_read(peer, 1000));
        CHECK(tailrtc_recvfrom(peer, rx, sizeof(rx), 0, NULL, NULL) > 0);
        CHECK(rx[1] == 104 && rx[3] == i);
    }

    rtc->audio_ring[0].len = 3;
    rtc->audio_ring[0].rtp_ts = 960;
    atomic_store(&rtc->audio_head, 1);
    uint8_t nack[64] = {0x81, 205, 0, 3, 0, 0, 0, 4, 0, 0, 0, 1, 0, 1};
    int len = 16;
    CHECK(tailrtc_srtp_protect_rtcp(receiver, nack, &len, sizeof(nack)) == 0);
    tailrtc_handle_rtcp_packet(rtc, nack, (size_t)len);
    for (int i = 0; i < 2; ++i) {
        CHECK(test_poll_read(peer, 1000));
        CHECK(tailrtc_recvfrom(peer, rx, sizeof(rx), 0, NULL, NULL) > 0);
        CHECK((rx[1] & 127) == (i == 0 ? 111 : 105));
    }
    CHECK(rtc->retransmitted_packets_sent == 1 && rtc->audio_packets_sent == 1);
    atomic_store(&rtc->audio_enabled, 0);
    CHECK(tailrtc_drain_tx_slab(rtc) == 0);
    CHECK(rtc->frames_transmitted == 1 && rtc->frames_discarded == 0);
    /* Expired consent must not let NACK trigger either audio or RTX. */
    uint64_t now = tailrtc_now_ms();
    if (now > 30001) {
        rtc->last_consent_ms = now - 30001;
        atomic_store(&rtc->audio_enabled, 1);
        rtc->audio_ring[1].len = 3;
        atomic_store(&rtc->audio_head, 2);
        uint8_t expired[64] = {0x81, 205, 0, 3, 0, 0, 0, 4, 0, 0, 0, 1, 0, 2};
        len = 16;
        CHECK(tailrtc_srtp_protect_rtcp(receiver, expired, &len, sizeof(expired)) == 0);
        tailrtc_handle_rtcp_packet(rtc, expired, (size_t)len);
        CHECK(rtc->nack_count == 2 && atomic_load(&rtc->audio_tail) == 1);
        CHECK(rtc->retransmitted_packets_sent == 1);
    }
    tailrtc_sock_close(peer);
    tailrtc_sock_close(rtc->sock);
    tailrtc_srtp_destroy(receiver);
    tailrtc_srtp_destroy(sender);
    tailrtc_mutex_destroy(&rtc->stats_lock);
    free(rtc);
}

void run_m3_audio_renegotiation_and_dc_scenario(void)
{
    test_audio_video_burst();
    session_cb_state_t cb_state;
    memset(&cb_state, 0, sizeof(cb_state));
    atomic_init(&cb_state.connected_count, 0);
    atomic_init(&cb_state.disconnected_count, 0);
    atomic_init(&cb_state.keyframe_req_count, 0);
    atomic_init(&cb_state.destroy_cb_done, 0);
    atomic_init(&cb_state.rtc_handle, NULL);
    atomic_init(&cb_state.dc_open_count, 0);
    atomic_init(&cb_state.dc_msg_count, 0);

    tailrtc_config_t cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.user_data = &cb_state;
    cfg.on_connected = on_connected_cb;
    cfg.on_disconnected = on_disconnected_cb;
    cfg.on_datachannel_open = on_dc_open_session_cb;
    cfg.on_datachannel_message = on_dc_msg_session_cb;
    cfg.max_bitrate_bps = 10000000u;
    cfg.mtu = 1200u;

    tailrtc_t *rtc = tailrtc_create(&cfg);
    CHECK(rtc != NULL);

    uint16_t server_port = tailrtc_local_port(rtc);
    CHECK(server_port > 0);

    uint16_t peer_port = 0;
    tailrtc_sock_t peer_sock = make_loopback_udp_sock(&peer_port);

    tailrtc_dtls_t *peer_dtls = tailrtc_dtls_create();
    CHECK(peer_dtls != NULL);

    const char *peer_ufrag = "m3ufrag1";
    const char *peer_pwd = "m3password12345678901234";
    const char *peer_fp = tailrtc_dtls_fingerprint(peer_dtls);

    /* Initial offer: video + SCTP application DataChannel (no audio yet) */
    char offer_sdp[2048];
    int olen = snprintf(
        offer_sdp, sizeof(offer_sdp),
        "v=0\r\n"
        "o=- 2001 2 IN IP4 127.0.0.1\r\n"
        "s=-\r\n"
        "t=0 0\r\n"
        "a=group:BUNDLE 0 1\r\n"
        "m=video 9 UDP/TLS/RTP/SAVPF 104\r\n"
        "c=IN IP4 127.0.0.1\r\n"
        "a=candidate:1 1 udp 2122260223 127.0.0.1 %u typ host generation 0\r\n"
        "a=ice-ufrag:%s\r\n"
        "a=ice-pwd:%s\r\n"
        "a=fingerprint:sha-256 %s\r\n"
        "a=setup:active\r\n"
        "a=mid:0\r\n"
        "a=recvonly\r\n"
        "a=rtcp-mux\r\n"
        "a=rtpmap:104 H264/90000\r\n"
        "a=fmtp:104 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=640032\r\n"
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n"
        "c=IN IP4 127.0.0.1\r\n"
        "a=mid:1\r\n"
        "a=sctp-port:5000\r\n"
        "a=max-message-size:262144\r\n",
        (unsigned)peer_port, peer_ufrag, peer_pwd, peer_fp);
    CHECK(olen > 0 && (size_t)olen < sizeof(offer_sdp));

    const char *host_ips[] = {"127.0.0.1"};
    char answer_sdp[4096];
    CHECK(tailrtc_handle_offer(rtc, offer_sdp, host_ips, 1, answer_sdp, sizeof(answer_sdp)) == 0);
    CHECK(strstr(answer_sdp, "UDP/DTLS/SCTP webrtc-datachannel") != NULL);
    CHECK(strstr(answer_sdp, "a=sctp-port:5000") != NULL);

    tailrtc_stats_t st;
    tailrtc_get_stats(rtc, &st);
    CHECK(st.audio_enabled == 0);

    char srv_ufrag[64], srv_pwd[128], srv_fp[128];
    CHECK(parse_answer_field(answer_sdp, "a=ice-ufrag:", srv_ufrag, sizeof(srv_ufrag)) == 0);
    CHECK(parse_answer_field(answer_sdp, "a=ice-pwd:", srv_pwd, sizeof(srv_pwd)) == 0);
    CHECK(parse_answer_field(answer_sdp, "a=fingerprint:sha-256 ", srv_fp, sizeof(srv_fp)) == 0);

    /* Establish ICE + DTLS */
    peer_udp_ctx_t pctx;
    tailrtc_srtp_keys_t peer_keys;
    const uint8_t tx_id[12] = {9, 8, 7, 6, 5, 4, 3, 2, 1, 10, 11, 12};
    establish_peer_ice_dtls(rtc, &cb_state, peer_dtls, &pctx, peer_sock, server_port,
                            srv_ufrag, srv_pwd, srv_fp, peer_ufrag,
                            0x2233445566778899ULL, tx_id, &peer_keys);

    tailrtc_srtp_t *peer_srtp = tailrtc_srtp_create(&peer_keys);
    CHECK(peer_srtp != NULL);

    /* Part A: Live SCTP-over-DTLS DataChannel handshake + bidirectional messages */
    peer_sctp_ctx_t psctx;
    memset(&psctx, 0, sizeof(psctx));
    psctx.dtls = peer_dtls;

    tailrtc_sctp_config_t scfg;
    memset(&scfg, 0, sizeof(scfg));
    scfg.local_port = 5000u;
    scfg.remote_port = 5000u;
    scfg.is_client = 1;
    scfg.cb_ctx = &psctx;
    scfg.send_cb = peer_sctp_send_cb;
    scfg.on_dc_message = peer_sctp_msg_cb;

    tailrtc_sctp_t *peer_sctp = tailrtc_sctp_create(&scfg);
    CHECK(peer_sctp != NULL);
    tailrtc_sctp_start(peer_sctp, tailrtc_now_ms());

    int dcep_sent = 0;
    int ping_sent = 0;
    int pong_sent = 0;
    const char *ping_msg = "{\"type\":\"ping\"}";
    const char *pong_msg = "{\"type\":\"pong\"}";

    uint64_t deadline = tailrtc_now_ms() + 5000ULL;
    while (tailrtc_now_ms() < deadline &&
           !(atomic_load(&cb_state.dc_msg_count) >= 1 && psctx.msg_count >= 1)) {
        if (test_poll_read(peer_sock, 10)) {
            uint8_t rx[2048];
            for (;;) {
                ssize_t n = tailrtc_recvfrom(peer_sock, rx, sizeof(rx), 0, NULL, NULL);
                if (n <= 0) break;
                if (tailrtc_demux_packet(rx, (size_t)n) == TAILRTC_PKT_DTLS) {
                    int drc = tailrtc_dtls_feed_packet(peer_dtls, rx, (size_t)n, &peer_keys);
                    CHECK(drc >= 0);
                    if (drc == 2) {
                        uint8_t sctp_buf[1600];
                        for (;;) {
                            int rlen = tailrtc_dtls_read_app_data(peer_dtls, sctp_buf, sizeof(sctp_buf));
                            if (rlen > 0) {
                                CHECK(tailrtc_sctp_feed_packet(peer_sctp, sctp_buf, (size_t)rlen, tailrtc_now_ms()) == 0);
                                continue;
                            }
                            CHECK(rlen == 0);
                            break;
                        }
                    }
                }
            }
        }
        uint64_t now = tailrtc_now_ms();
        tailrtc_sctp_tick(peer_sctp, now);

        if (!dcep_sent && tailrtc_sctp_is_established(peer_sctp)) {
            uint8_t dcep_open[12 + 5];
            memset(dcep_open, 0, sizeof(dcep_open));
            dcep_open[0] = 0x03u;
            dcep_open[9] = 5u;
            memcpy(dcep_open + 12, "input", 5);
            CHECK(tailrtc_sctp_send_message(peer_sctp, 0u, 50u, dcep_open, sizeof(dcep_open), now) == 0);
            dcep_sent = 1;
        }
        if (!ping_sent && tailrtc_sctp_is_dc_open(peer_sctp)) {
            CHECK(tailrtc_sctp_enqueue_text(peer_sctp, ping_msg, strlen(ping_msg)) == 0);
            ping_sent = 1;
        }
        if (!pong_sent && atomic_load(&cb_state.dc_open_count) >= 1) {
            CHECK(tailrtc_send_datachannel(rtc, pong_msg, strlen(pong_msg)) == 0);
            pong_sent = 1;
        }
    }

    CHECK(atomic_load(&cb_state.dc_open_count) == 1);
    CHECK(strcmp(cb_state.dc_label, "input") == 0);
    CHECK(atomic_load(&cb_state.dc_msg_count) == 1);
    CHECK(strcmp(cb_state.dc_last_msg, ping_msg) == 0);
    CHECK(psctx.msg_count == 1);
    CHECK(strcmp(psctx.last_msg, pong_msg) == 0);

    /* Part B: Renegotiate offer to ENABLE audio -> send encrypted SRTP Opus packets */
    char audio_offer_sdp[2560];
    olen = snprintf(
        audio_offer_sdp, sizeof(audio_offer_sdp),
        "v=0\r\n"
        "o=- 2001 3 IN IP4 127.0.0.1\r\n"
        "s=-\r\n"
        "t=0 0\r\n"
        "a=group:BUNDLE 0 1 2\r\n"
        "m=video 9 UDP/TLS/RTP/SAVPF 104\r\n"
        "c=IN IP4 127.0.0.1\r\n"
        "a=candidate:1 1 udp 2122260223 127.0.0.1 %u typ host generation 0\r\n"
        "a=ice-ufrag:%s\r\n"
        "a=ice-pwd:%s\r\n"
        "a=fingerprint:sha-256 %s\r\n"
        "a=setup:active\r\n"
        "a=mid:0\r\n"
        "a=recvonly\r\n"
        "a=rtcp-mux\r\n"
        "a=rtpmap:104 H264/90000\r\n"
        "a=fmtp:104 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=640032\r\n"
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n"
        "c=IN IP4 127.0.0.1\r\n"
        "a=mid:1\r\n"
        "a=sctp-port:5000\r\n"
        "a=max-message-size:262144\r\n"
        "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
        "c=IN IP4 127.0.0.1\r\n"
        "a=mid:2\r\n"
        "a=recvonly\r\n"
        "a=rtcp-mux\r\n"
        "a=rtpmap:111 opus/48000/2\r\n"
        "a=fmtp:111 minptime=10;useinbandfec=1;stereo=1\r\n",
        (unsigned)peer_port, peer_ufrag, peer_pwd, peer_fp);
    CHECK(olen > 0 && (size_t)olen < sizeof(audio_offer_sdp));

    CHECK(tailrtc_renegotiate_offer(rtc, audio_offer_sdp, host_ips, 1, answer_sdp, sizeof(answer_sdp)) == 0);
    CHECK(strstr(answer_sdp, "m=audio ") != NULL);
    CHECK(strstr(answer_sdp, "UDP/TLS/RTP/SAVPF 111") != NULL);
    CHECK(strstr(answer_sdp, "a=rtpmap:111 opus/48000/2") != NULL);

    tailrtc_get_stats(rtc, &st);
    CHECK(st.audio_enabled == 1);
    CHECK(st.audio_stereo == 1);

    const uint8_t opus_frame[32] = {
        0xF8, 0xFF, 0xFE, 0x01, 0x02, 0x03, 0x04, 0x05,
        0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80,
        0x90, 0xA0, 0xB0, 0xC0, 0xD0, 0xE0, 0xF0, 0x0F,
        0x1E, 0x2D, 0x3C, 0x4B, 0x5A, 0x69, 0x78, 0x87
    };
    CHECK(tailrtc_send_audio_packet(rtc, opus_frame, sizeof(opus_frame), 960u) == 0);
    CHECK(tailrtc_send_audio_packet(rtc, opus_frame, sizeof(opus_frame), 1920u) == 0);

    int audio_pkts_received = 0;
    deadline = tailrtc_now_ms() + 2000ULL;
    while (tailrtc_now_ms() < deadline && audio_pkts_received < 2) {
        if (test_poll_read(peer_sock, 10)) {
            uint8_t rx[2048];
            for (;;) {
                ssize_t n = tailrtc_recvfrom(peer_sock, rx, sizeof(rx), 0, NULL, NULL);
                if (n <= 0) break;
                if (tailrtc_demux_packet(rx, (size_t)n) == TAILRTC_PKT_RTP) {
                    int rlen = (int)n;
                    CHECK(tailrtc_srtp_unprotect_rtp(peer_srtp, rx, &rlen) == 0);
                    CHECK(rlen == (int)(12u + sizeof(opus_frame)));
                    uint8_t pt = (uint8_t)(rx[1] & 0x7Fu);
                    uint32_t ts = ((uint32_t)rx[4] << 24) | ((uint32_t)rx[5] << 16) |
                                  ((uint32_t)rx[6] << 8)  | (uint32_t)rx[7];
                    CHECK(pt == 111u);
                    CHECK(ts == (audio_pkts_received == 0 ? 960u : 1920u));
                    CHECK(memcmp(rx + 12u, opus_frame, sizeof(opus_frame)) == 0);
                    audio_pkts_received++;
                }
            }
        }
    }
    CHECK(audio_pkts_received == 2);
    deadline = tailrtc_now_ms() + 500ULL;
    do {
        tailrtc_get_stats(rtc, &st);
        if (st.audio_packets_sent >= 2u) break;
        test_usleep(5000);
    } while (tailrtc_now_ms() < deadline);
    CHECK(st.audio_packets_sent == 2u && st.audio_bytes_sent > 0u);

    const size_t large_sizes[] = {482u, 640u, 1024u, 1200u};
    uint8_t large_opus[1201];
    make_padded_opus(large_opus, sizeof(large_opus));
    CHECK(tailrtc_send_audio_packet(rtc, large_opus, 1201u, 2880u) == -1);
    CHECK(tailrtc_send_audio_packet(rtc, large_opus, 0u, 2880u) == -1);
    for (size_t i = 0; i < sizeof(large_sizes) / sizeof(large_sizes[0]); ++i) {
        make_padded_opus(large_opus, large_sizes[i]);
        uint32_t timestamp = (uint32_t)(i + 3u) * 960u;
        CHECK(tailrtc_send_audio_packet(rtc, large_opus, large_sizes[i], timestamp) == 0);
        uint64_t limit = tailrtc_now_ms() + 1000u;
        int received = 0;
        while (!received && tailrtc_now_ms() < limit) {
            if (!test_poll_read(peer_sock, 10)) continue;
            uint8_t rx[2048];
            ssize_t n = tailrtc_recvfrom(peer_sock, rx, sizeof(rx), 0, NULL, NULL);
            if (n <= 0 || tailrtc_demux_packet(rx, (size_t)n) != TAILRTC_PKT_RTP) continue;
            CHECK(n <= 1240);
            int rlen = (int)n;
            CHECK(tailrtc_srtp_unprotect_rtp(peer_srtp, rx, &rlen) == 0);
            CHECK(rlen == (int)(12u + large_sizes[i]));
            uint32_t ts = ((uint32_t)rx[4] << 24) | ((uint32_t)rx[5] << 16) |
                          ((uint32_t)rx[6] << 8) | (uint32_t)rx[7];
            CHECK(ts == timestamp);
            CHECK(memcmp(rx + 12u, large_opus, large_sizes[i]) == 0);
            received = 1;
        }
        CHECK(received);
    }
    printf("audio payload contract: 482,640,1024,1200 accepted; 1201 rejected; wire <=1240\n");

    /* Part C: Renegotiate offer to DISABLE audio (a=inactive audio m-section) -> verify audio_enabled clears & packets drop */
    char inactive_audio_offer[2560];
    snprintf(inactive_audio_offer, sizeof(inactive_audio_offer),
             "%s"
             "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
             "c=IN IP4 0.0.0.0\r\n"
             "a=mid:2\r\n"
             "a=inactive\r\n"
             "a=rtcp-mux\r\n"
             "a=rtpmap:111 opus/48000/2\r\n",
             offer_sdp);
    CHECK(tailrtc_renegotiate_offer(rtc, inactive_audio_offer, host_ips, 1, answer_sdp, sizeof(answer_sdp)) == 0);
    CHECK(strstr(answer_sdp, "a=inactive\r\n") != NULL);
    tailrtc_get_stats(rtc, &st);
    CHECK(st.audio_enabled == 0);
    CHECK(st.audio_stereo == 0);

    CHECK(tailrtc_send_audio_packet(rtc, opus_frame, sizeof(opus_frame), 2880u) == 0);
    test_usleep(30000);
    tailrtc_get_stats(rtc, &st);
    CHECK(st.audio_packets_sent == 6u);

    tailrtc_sctp_destroy(peer_sctp);
    tailrtc_destroy(rtc);
    tailrtc_srtp_destroy(peer_srtp);
    tailrtc_dtls_destroy(peer_dtls);
    tailrtc_sock_close(peer_sock);
}

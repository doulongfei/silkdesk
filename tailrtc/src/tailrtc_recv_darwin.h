#pragma once

#include <stddef.h>
#include <stdint.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <net/if_dl.h>
#include <netinet/in.h>

/* Kernel-supplied receive interface is mandatory for scoped sockets.
   A discarded packet returns zero, just like an empty datagram. */
static inline ssize_t tailrtc_recv_scoped(int fd, uint32_t index, uint8_t *buf, size_t cap,
                                          struct sockaddr_storage *from, socklen_t *len)
{
    union { struct cmsghdr align; unsigned char data[256]; } control;
    struct iovec vec = { .iov_base = buf, .iov_len = cap };
    struct msghdr msg = {0};
    msg.msg_name = from;
    msg.msg_namelen = *len;
    msg.msg_iov = &vec;
    msg.msg_iovlen = 1;
    msg.msg_control = control.data;
    msg.msg_controllen = sizeof(control.data);
    ssize_t n = recvmsg(fd, &msg, 0);
    if (n <= 0) {
        return n;
    }
    *len = msg.msg_namelen;
    if (msg.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) {
        return 0;
    }
    for (struct cmsghdr *h = CMSG_FIRSTHDR(&msg); h; h = CMSG_NXTHDR(&msg, h)) {
        if (h->cmsg_level == IPPROTO_IP && h->cmsg_type == IP_RECVIF &&
            h->cmsg_len >= CMSG_LEN(offsetof(struct sockaddr_dl, sdl_data))) {
            const struct sockaddr_dl *link = (const struct sockaddr_dl *)CMSG_DATA(h);
            return link->sdl_index == index ? n : 0;
        }
    }
    return 0;
}

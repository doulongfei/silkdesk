#include "../src/tailrtc_recv_darwin.h"
#include <assert.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <unistd.h>

int main(void)
{
    alarm(10);
    unsigned index = if_nametoindex("lo0");
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    assert(index && fd >= 0);
    struct sockaddr_in addr = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t size = sizeof(addr);
    assert(setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index)) == 0);
    assert(bind(fd, (struct sockaddr *)&addr, size) == 0);
    assert(getsockname(fd, (struct sockaddr *)&addr, &size) == 0);

    /* Missing metadata, wrong interface, truncated payload, valid packet. */
    for (int i = 0; i < 4; ++i) {
        int on = i != 0;
        assert(setsockopt(fd, IPPROTO_IP, IP_RECVIF, &on, sizeof(on)) == 0);
        assert(sendto(fd, "vpn", 3, 0, (struct sockaddr *)&addr, size) == 3);
        struct sockaddr_storage from;
        socklen_t len = sizeof(from);
        uint8_t data[4];
        ssize_t n = tailrtc_recv_scoped(fd, i == 1 ? index + 1 : index, data,
                                        i == 2 ? 1 : sizeof(data), &from, &len);
        assert(n == (i == 3 ? 3 : 0));
    }
    close(fd);
    return 0;
}

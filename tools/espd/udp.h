// udp.h — 单向 UDP 帧发送，协议与 docs/PROTOCOL.md 完全一致
//
// 悬浮窗（ScOverlay）在 127.0.0.1:<port> 上收文本帧，端口来自 espd.conf 的 port=：
//   FRAME\n
//   U <nx> <ny> <hp> <mx> 0 <cd> <dist> <oa>\n   （0~N 行）
//   A <nx> <ny> <ang> <vang> <spd>\n           （可选 1 行）
//   END\n
// 进程外 espd 只是换了个生产者，字节格式一字不改 → 悬浮窗零改动。
#ifndef ESPD_UDP_H
#define ESPD_UDP_H

#include <stdint.h>
#include <stddef.h>   /* size_t：udp_send 的签名用到，不能依赖其他头的副作用 */

typedef struct {
    int fd;
    uint16_t port;
} udp_sock;

/* 创建 UDP socket（不 connect，每次 sendto 到 127.0.0.1:port）。成功 0 */
int  udp_open(udp_sock *s, uint16_t port);
void udp_close(udp_sock *s);

/* 发送一整帧（buf 通常以 "FRAME\n" 开头 "END\n" 结尾）。成功返回发出字节数 */
int  udp_send(udp_sock *s, const char *buf, size_t len);

#endif

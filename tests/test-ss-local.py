#!/usr/bin/env python3
"""Test the built ss-local with a loopback-only mock node. No real credentials."""
import contextlib
import ipaddress
import socket
import subprocess
import sys
import time

LOCAL = '127.0.0.1'


def bound(kind=socket.SOCK_STREAM, port=0):
    sock = socket.socket(socket.AF_INET, kind)
    sock.bind((LOCAL, port))
    sock.settimeout(2)
    return sock


def address(host):
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return bytes((3, len(host))) + host.encode()
    return (b'\x01' if ip.version == 4 else b'\x04') + ip.packed


@contextlib.contextmanager
def relay(binary, node, port):
    with bound() as tcp, bound(socket.SOCK_DGRAM, tcp.getsockname()[1]):
        local = tcp.getsockname()
    cmd = [binary, '-b', LOCAL, '-l', str(local[1]), '-s', node, '-p', str(port),
           '-u', '-m', 'aes-128-gcm', '-k', 'offline-test']
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as proc:
        try:
            if node == '::1':
                output = proc.communicate(timeout=5)[0]
                assert proc.returncode and b'no usable IPv4 address' in output, output
            else:
                for _ in range(100):
                    if proc.poll() is not None:
                        raise AssertionError(proc.stdout.read())
                    try:
                        socket.create_connection(local, timeout=1).close()
                        break
                    except ConnectionRefusedError:
                        time.sleep(.05)
                else:
                    raise AssertionError('ss-local did not start')
            yield local
        finally:
            if proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)


def test(binary):
    with bound() as tcp, bound(socket.SOCK_DGRAM, tcp.getsockname()[1]) as udp, bound(socket.SOCK_DGRAM) as client:
        tcp.listen()
        port = tcp.getsockname()[1]
        with relay(binary, '::1', port):
            pass
        with relay(binary, 'localhost', port) as local:
            for dest, allowed in [(address('2001:db8::1'), False), (b'\x03\x05[::1]', False),
                                  (address('192.0.2.1'), True), (address('example.test'), True)]:
                target = dest + b'\x01\xbb'
                with socket.create_connection(local, timeout=2) as sock:
                    sock.sendall(b'\x05\x01\x00')
                    assert sock.recv(2, socket.MSG_WAITALL) == b'\x05\x00'
                    sock.sendall(b'\x05\x01\x00' + target)
                    reply = sock.recv(10, socket.MSG_WAITALL)
                    assert reply[:2] == (b'\x05\x00' if allowed else b'\x05\x08'), reply
                    if allowed:
                        sock.sendall(b'test')
                        with tcp.accept()[0] as upstream:
                            upstream.settimeout(2)
                            assert upstream.recv(1024)
                client.sendto(b'\x00\x00\x00' + target + b'test', local)
                udp.settimeout(2 if allowed else .25)
                try:
                    assert udp.recv(1024) and allowed
                except socket.timeout:
                    assert not allowed
    print('PASS: IPv4 node resolution, SOCKS5 TCP/UDP, IPv6 rejection')


if __name__ == '__main__':
    test(sys.argv[1])

"""names.py PCAP: the names a machine asked for: DNS questions, TLS server names (SNI) and addresses connected to, one line each with the count"""
import subprocess, sys
from collections import Counter
c = Counter()
for f, n in (('dns.flags.response==0', 'dns.qry.name'), ('tls.handshake.type==1', 'tls.handshake.extensions_server_name'), ('tcp.flags.syn==1 && tcp.flags.ack==0', 'ip.dst'), ('tcp.flags.syn==1 && tcp.flags.ack==0', 'ipv6.dst'), ('http.request', 'http.host')):
    for l in subprocess.run(['tshark', '-r', sys.argv[1], '-Y', f, '-T', 'fields', '-e', n], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout.split('\n'):
        if l: c[n, l] += 1
for (n, v), k in sorted(c.items()): print(k, n, v)

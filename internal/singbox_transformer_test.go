package internal

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/url"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestFromSingBoxJSON(t *testing.T) {
	input := []byte(`{
		"inbounds": [{"type":"http","tag":"inbound","listen":"127.0.0.1","listen_port":8080}],
		"outbounds": [
			{"type":"direct","tag":"direct"},
			{"type":"ss","tag":"ss-node","server":"8.8.8.8","server_port":443,"method":"aes-256-gcm","password":"ss-pass"}
		]
	}`)

	require.Equal(t, "ss://"+base64.StdEncoding.EncodeToString([]byte("aes-256-gcm:ss-pass"))+"@8.8.8.8:443\n", string(FromSingBox(input, "")))
}

func TestFromSingBoxSupportedOutboundTypes(t *testing.T) {
	input := []byte(`outbounds:
  - type: shadowsocks
    tag: ss
    server: 8.8.8.8
    server_port: 443
    method: aes-256-gcm
    password: ss-pass
  - type: vmess
    tag: vmess
    server: 8.8.8.8
    server_port: 443
    uuid: 75a0885f-0ca5-42a4-8651-391cf8193154
    security: auto
    packet_encoding: xudp
    tls:
      enabled: true
      server_name: tls.example.com
      alpn: [h2, http/1.1]
      utls:
        enabled: true
        fingerprint: chrome
    transport:
      type: ws
      path: /vm
      headers:
        Host: ws.example.com
  - type: vless
    tag: vless
    server: 8.8.8.8
    server_port: 443
    uuid: 75a0885f-0ca5-42a4-8651-391cf8193154
    flow: xtls-rprx-vision
    packet_encoding: xudp
    tls:
      enabled: true
      server_name: tls.example.com
      alpn: [h2]
      utls:
        enabled: true
        fingerprint: firefox
      reality:
        enabled: true
        public_key: reality-public-key
        short_id: abcd
    transport:
      type: grpc
      service_name: grpc-service
  - type: trojan
    tag: trojan
    server: 8.8.8.8
    server_port: 443
    password: trojan-pass
    tls:
      enabled: true
      server_name: tls.example.com
      alpn: [h2]
    transport:
      type: http
      path: /trojan
      host: [host.example.com]
  - type: hysteria2
    tag: hy2
    server: 8.8.8.8
    server_port: 443
    password: hy2-pass
    obfs:
      type: salamander
      password: obfs-pass
    tls:
      enabled: true
      server_name: tls.example.com
      alpn: [h3]
      utls:
        enabled: true
        fingerprint: chrome
  - type: tuic
    tag: tuic
    server: 8.8.8.8
    server_port: 443
    uuid: 75a0885f-0ca5-42a4-8651-391cf8193154
    password: tuic-pass
    congestion_control: bbr
    udp_relay_mode: native
    zero_rtt_handshake: true
    tls:
      enabled: true
      server_name: tls.example.com
      alpn: [h3]
  - type: socks
    tag: socks
    server: 8.8.8.8
    server_port: 1080
    version: "5"
    username: socks-user
    password: socks-pass
  - type: http
    tag: http
    server: 8.8.8.8
    server_port: 8080
    username: http-user
    password: http-pass
  - type: https
    tag: https
    server: 8.8.8.8
    server_port: 8443
    tls:
      enabled: true
      server_name: 8.8.8.8
`)

	lines := strings.Fields(string(FromSingBox(input, "")))
	require.Len(t, lines, 9)

	proxies := make(map[string]*url.URL, len(lines))
	for _, line := range lines {
		proxy, err := ParseProxyURL("auto", line)
		require.NoError(t, err, line)
		parsed, err := url.Parse(line)
		require.NoError(t, err)
		proxies[parsed.Scheme] = parsed
		require.NotEmpty(t, proxy.String())
	}

	require.Contains(t, proxies, "ss")
	require.Contains(t, proxies, "vmess")
	require.Contains(t, proxies, "vless")
	require.Contains(t, proxies, "trojan")
	require.Contains(t, proxies, "hy2")
	require.Contains(t, proxies, "tuic")
	require.Contains(t, proxies, "socks5")
	require.Contains(t, proxies, "http")
	require.Contains(t, proxies, "https")

	vmessPayload, err := base64.StdEncoding.DecodeString(proxies["vmess"].Host)
	require.NoError(t, err)
	var vmess map[string]any
	require.NoError(t, json.Unmarshal(vmessPayload, &vmess))
	require.Equal(t, "ws", vmess["net"])
	require.Equal(t, "/vm", vmess["path"])
	require.Equal(t, "ws.example.com", vmess["host"])
	require.Equal(t, "h2,http/1.1", vmess["alpn"])
	require.Equal(t, "chrome", vmess["fp"])
	require.Equal(t, "xudp", vmess["packetEncoding"])

	vlessQuery := proxies["vless"].Query()
	require.Equal(t, "reality", vlessQuery.Get("security"))
	require.Equal(t, "reality-public-key", vlessQuery.Get("pbk"))
	require.Equal(t, "abcd", vlessQuery.Get("sid"))
	require.Equal(t, "grpc", vlessQuery.Get("type"))
	require.Equal(t, "grpc-service", vlessQuery.Get("serviceName"))
	require.Equal(t, "firefox", vlessQuery.Get("fp"))
	require.Equal(t, "h2", vlessQuery.Get("alpn"))
	require.Equal(t, "xudp", vlessQuery.Get("packetEncoding"))

	trojanQuery := proxies["trojan"].Query()
	require.Equal(t, "http", trojanQuery.Get("type"))
	require.Equal(t, "/trojan", trojanQuery.Get("path"))
	require.Equal(t, "host.example.com", trojanQuery.Get("host"))
	require.Equal(t, "h2", trojanQuery.Get("alpn"))

	hy2Query := proxies["hy2"].Query()
	require.Equal(t, "tls.example.com", hy2Query.Get("sni"))
	require.Equal(t, "salamander", hy2Query.Get("obfs"))
	require.Equal(t, "obfs-pass", hy2Query.Get("obfs-password"))
	require.Equal(t, "chrome", hy2Query.Get("fp"))
	require.Equal(t, "h3", hy2Query.Get("alpn"))

	tuicQuery := proxies["tuic"].Query()
	require.Equal(t, "tls.example.com", tuicQuery.Get("sni"))
	require.Equal(t, "bbr", tuicQuery.Get("congestion_control"))
	require.Equal(t, "native", tuicQuery.Get("udp_relay_mode"))
	require.Equal(t, "1", tuicQuery.Get("zero_rtt_handshake"))
	require.Equal(t, "h3", tuicQuery.Get("alpn"))
	require.Equal(t, "http-user:http-pass", proxies["http"].User.String())
	require.Equal(t, "socks-user:socks-pass", proxies["socks5"].User.String())
}

func TestFromSingBoxUsesSupportedTransportAndTLSAliases(t *testing.T) {
	input := []byte(`outbounds:
  - type: vless
    address: 1.1.1.1
    port: "443"
    uuid: 75a0885f-0ca5-42a4-8651-391cf8193154
    tls:
      enabled: true
      alpn: h2
    transport:
      type: http
      path: /h2
      host: h2.example.com
`)
	line := strings.TrimSpace(string(FromSingBox(input, "")))
	require.NotEmpty(t, line)
	proxyURL, err := url.Parse(line)
	require.NoError(t, err)
	require.Equal(t, "1.1.1.1", proxyURL.Hostname())
	require.Equal(t, "http", proxyURL.Query().Get("type"))
	require.Equal(t, "/h2", proxyURL.Query().Get("path"))
	require.Equal(t, "h2.example.com", proxyURL.Query().Get("host"))
	require.Equal(t, "h2", proxyURL.Query().Get("alpn"))
}

func TestFromSingBoxHTTPSOutbound(t *testing.T) {
	input := []byte(`outbounds:
  - type: https
    server: 8.8.8.8
    server_port: 8443
    tls:
      enabled: true
      server_name: 8.8.8.8
`)
	require.Equal(t, "https://8.8.8.8:8443\n", string(FromSingBox(input, "")))
}

func TestFromSingBoxSkipsInvalidAndNonProxyOutbounds(t *testing.T) {
	input := []byte(`inbounds:
  - type: socks
    server: 8.8.8.8
    server_port: 1080
outbounds:
  - type: direct
  - type: block
  - type: dns
  - type: selector
  - type: urltest
  - type: socks
    server: 10.0.0.1
    server_port: 1080
  - type: socks
    server: 8.8.8.8
    server_port: 0
  - type: socks
    server: 8.8.8.8
    server_port: 1080
    version: "${PORT_TUIC}"
  - type: socks
    server: 8.8.8.8
    server_port: 1080
    version: "6"
  - type: unknown
    server: 8.8.8.8
    server_port: 1080
  - type: socks
    server: 8.8.8.8
    server_port: "1080?"
  - type: socks
    server_port: 1080
  - type: socks
    server: 8.8.8.8
    server_port: 1080
    tls:
      enabled: true
      ech: {}
  - type: socks
    server: 8.8.8.8
    server_port: 1080
`)

	require.Equal(t, "socks5://8.8.8.8:1080\n", string(FromSingBox(input, "")))
}

func TestFromSingBoxRejectsNonPublicAndLocalServers(t *testing.T) {
	for _, server := range []string{
		"0.0.0.0",
		"10.0.0.1",
		"127.0.0.1",
		"169.254.1.1",
		"192.168.1.1",
		"::",
		"::1",
		"fc00::1",
		"fe80::1",
		"localhost",
		"proxy.local",
	} {
		t.Run(server, func(t *testing.T) {
			input := []byte(fmt.Sprintf("outbounds:\n  - type: socks\n    server: %q\n    server_port: 1080\n", server))
			require.Empty(t, FromSingBox(input, ""))
		})
	}
}

func TestFromSingBoxRejectsMalformedDocumentsAndLimits(t *testing.T) {
	for _, input := range [][]byte{
		nil,
		[]byte(""),
		[]byte("{"),
		[]byte("inbounds: []"),
		[]byte("outbounds: {}"),
		[]byte("outbounds: []\n---\noutbounds: []"),
		[]byte(strings.Repeat("x", maxFeedSizeBytes+1)),
		[]byte("outbounds:\n" + strings.Repeat("  - type: direct\n", maxSingBoxOutbounds+1)),
	} {
		require.Empty(t, FromSingBox(input, ""))
	}
}

func TestSingBoxOutputSizeLimit(t *testing.T) {
	var output bytes.Buffer
	require.True(t, appendSingBoxOutput(&output, "a", 2))
	require.False(t, appendSingBoxOutput(&output, "b", 3))
	require.Equal(t, "a\n", output.String())
}

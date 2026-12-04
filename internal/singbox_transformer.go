package internal

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"strconv"
	"strings"

	"gopkg.in/yaml.v3"
)

const (
	maxSingBoxOutbounds = 100000
	maxSingBoxOutput    = maxFeedSizeBytes
)

type singBoxOutbound struct {
	Type              string            `yaml:"type"`
	Tag               string            `yaml:"tag"`
	Server            string            `yaml:"server"`
	Address           string            `yaml:"address"`
	ServerPort        singBoxPort       `yaml:"server_port"`
	Port              singBoxPort       `yaml:"port"`
	Method            string            `yaml:"method"`
	Password          string            `yaml:"password"`
	Username          string            `yaml:"username"`
	UUID              string            `yaml:"uuid"`
	Version           string            `yaml:"version"`
	Security          string            `yaml:"security"`
	AlterID           int               `yaml:"alter_id"`
	Flow              string            `yaml:"flow"`
	PacketEncoding    string            `yaml:"packet_encoding"`
	TLS               *singBoxTLS       `yaml:"tls"`
	Transport         *singBoxTransport `yaml:"transport"`
	Obfs              *singBoxObfs      `yaml:"obfs"`
	CongestionControl string            `yaml:"congestion_control"`
	UDPRelayMode      string            `yaml:"udp_relay_mode"`
	ZeroRTTHandshake  bool              `yaml:"zero_rtt_handshake"`
	UpMbps            int               `yaml:"up_mbps"`
	DownMbps          int               `yaml:"down_mbps"`
}

type singBoxTLS struct {
	Enabled    bool              `yaml:"enabled"`
	ServerName string            `yaml:"server_name"`
	Insecure   bool              `yaml:"insecure"`
	ALPN       singBoxStringList `yaml:"alpn"`
	UTLS       *singBoxUTLS      `yaml:"utls"`
	Reality    *singBoxReality   `yaml:"reality"`
}

type singBoxUTLS struct {
	Enabled     bool   `yaml:"enabled"`
	Fingerprint string `yaml:"fingerprint"`
}

type singBoxReality struct {
	Enabled   bool   `yaml:"enabled"`
	PublicKey string `yaml:"public_key"`
	ShortID   string `yaml:"short_id"`
}

type singBoxTransport struct {
	Type        string            `yaml:"type"`
	Path        string            `yaml:"path"`
	Method      string            `yaml:"method"`
	Host        singBoxStringList `yaml:"host"`
	Headers     map[string]string `yaml:"headers"`
	ServiceName string            `yaml:"service_name"`
}

type singBoxObfs struct {
	Type     string `yaml:"type"`
	Password string `yaml:"password"`
}

type singBoxStringList []string

func (values *singBoxStringList) UnmarshalYAML(node *yaml.Node) error {
	switch node.Kind {
	case yaml.ScalarNode:
		if node.Tag != "!!str" {
			return fmt.Errorf("expected a string")
		}
		*values = []string{node.Value}
		return nil
	case yaml.SequenceNode:
		result := make([]string, 0, len(node.Content))
		for _, item := range node.Content {
			if item.Kind != yaml.ScalarNode || item.Tag != "!!str" {
				return fmt.Errorf("expected a sequence of strings")
			}
			result = append(result, item.Value)
		}
		*values = result
		return nil
	default:
		return fmt.Errorf("expected a string or sequence of strings")
	}
}

type singBoxPort int

func (port *singBoxPort) UnmarshalYAML(node *yaml.Node) error {
	if node.Kind != yaml.ScalarNode || (node.Tag != "!!int" && node.Tag != "!!str") {
		return fmt.Errorf("port must be an integer or digit-only string")
	}
	value := node.Value
	for _, char := range value {
		if char < '0' || char > '9' {
			return fmt.Errorf("port must be an integer or digit-only string")
		}
	}
	parsed, err := strconv.Atoi(value)
	if err != nil || parsed < 1 || parsed > 65535 {
		return fmt.Errorf("port must be in range [1, 65535]")
	}
	*port = singBoxPort(parsed)
	return nil
}

type singBoxTLSOptions struct {
	enabled     bool
	serverName  string
	insecure    bool
	alpn        []string
	fingerprint string
	reality     *ClashRealityOpts
}

func FromSingBox(data []byte, options string) []byte {
	if validateSingBoxTransformerOptions(options) != nil || len(data) == 0 || len(data) > maxFeedSizeBytes {
		return nil
	}

	decoder := yaml.NewDecoder(bytes.NewReader(data))
	var document yaml.Node
	if err := decoder.Decode(&document); err != nil {
		return nil
	}
	var trailing yaml.Node
	if err := decoder.Decode(&trailing); err == nil {
		return nil
	} else if err != io.EOF {
		return nil
	}
	if document.Kind != yaml.DocumentNode || len(document.Content) != 1 || document.Content[0].Kind != yaml.MappingNode {
		return nil
	}

	var outboundsNode *yaml.Node
	for index := 0; index+1 < len(document.Content[0].Content); index += 2 {
		key := document.Content[0].Content[index]
		if key.Kind == yaml.ScalarNode && key.Value == "outbounds" {
			if outboundsNode != nil {
				return nil
			}
			outboundsNode = document.Content[0].Content[index+1]
		}
	}
	if outboundsNode == nil || outboundsNode.Kind != yaml.SequenceNode || len(outboundsNode.Content) > maxSingBoxOutbounds {
		return nil
	}

	var output bytes.Buffer
	seen := make(map[string]struct{}, len(outboundsNode.Content))
	for _, node := range outboundsNode.Content {
		if node.Kind != yaml.MappingNode || hasSingBoxPlaceholder(node) || !singBoxNestedFieldsSupported(node) {
			continue
		}
		var outbound singBoxOutbound
		if err := node.Decode(&outbound); err != nil {
			continue
		}
		if !singBoxOutboundFieldsSupported(node, strings.ToLower(outbound.Type)) {
			continue
		}
		proxyURL, ok := buildSingBoxProxyURL(outbound)
		if !ok {
			continue
		}
		if _, exists := seen[proxyURL]; exists {
			continue
		}
		if _, err := ParseProxyURL("auto", proxyURL); err != nil {
			continue
		}
		if !appendSingBoxOutput(&output, proxyURL, maxSingBoxOutput) {
			return nil
		}
		seen[proxyURL] = struct{}{}
	}
	return output.Bytes()
}

func validateSingBoxTransformerOptions(options string) error {
	if strings.TrimSpace(options) != "" {
		return errors.New("singbox transformer does not accept options")
	}
	return nil
}

func singBoxNestedFieldsSupported(outbound *yaml.Node) bool {
	for index := 0; index+1 < len(outbound.Content); index += 2 {
		key := outbound.Content[index]
		if key.Kind != yaml.ScalarNode {
			return false
		}
		var allowed map[string]struct{}
		switch key.Value {
		case "tls":
			allowed = map[string]struct{}{
				"enabled": {}, "server_name": {}, "insecure": {}, "alpn": {}, "utls": {}, "reality": {},
			}
		case "transport":
			allowed = map[string]struct{}{
				"type": {}, "path": {}, "method": {}, "host": {}, "headers": {}, "service_name": {},
			}
		case "obfs":
			allowed = map[string]struct{}{"type": {}, "password": {}}
		default:
			continue
		}
		value := outbound.Content[index+1]
		if value.Kind != yaml.MappingNode {
			return false
		}
		for nestedIndex := 0; nestedIndex+1 < len(value.Content); nestedIndex += 2 {
			nestedKey := value.Content[nestedIndex]
			if nestedKey.Kind != yaml.ScalarNode {
				return false
			}
			if key.Value == "tls" && (nestedKey.Value == "utls" || nestedKey.Value == "reality") {
				var nestedAllowed map[string]struct{}
				switch nestedKey.Value {
				case "utls":
					nestedAllowed = map[string]struct{}{"enabled": {}, "fingerprint": {}}
				case "reality":
					nestedAllowed = map[string]struct{}{"enabled": {}, "public_key": {}, "short_id": {}}
				}
				nestedValue := value.Content[nestedIndex+1]
				if nestedValue.Kind != yaml.MappingNode || !singBoxMappingHasOnlyFields(nestedValue, nestedAllowed) {
					return false
				}
				continue
			}
			if _, ok := allowed[nestedKey.Value]; !ok {
				return false
			}
		}
	}
	return true
}

func singBoxOutboundFieldsSupported(outbound *yaml.Node, outboundType string) bool {
	allowed := map[string]struct{}{
		"type": {}, "tag": {}, "server": {}, "address": {}, "server_port": {}, "port": {}, "tcp_fast_open": {},
	}
	switch outboundType {
	case "shadowsocks", "ss":
		allowed["method"] = struct{}{}
		allowed["password"] = struct{}{}
	case "vmess":
		allowed["uuid"] = struct{}{}
		allowed["security"] = struct{}{}
		allowed["alter_id"] = struct{}{}
		allowed["tls"] = struct{}{}
		allowed["transport"] = struct{}{}
		allowed["packet_encoding"] = struct{}{}
	case "vless":
		allowed["uuid"] = struct{}{}
		allowed["flow"] = struct{}{}
		allowed["tls"] = struct{}{}
		allowed["transport"] = struct{}{}
		allowed["packet_encoding"] = struct{}{}
	case "trojan":
		allowed["password"] = struct{}{}
		allowed["tls"] = struct{}{}
		allowed["transport"] = struct{}{}
	case "hysteria2":
		allowed["password"] = struct{}{}
		allowed["obfs"] = struct{}{}
		allowed["tls"] = struct{}{}
		allowed["up_mbps"] = struct{}{}
		allowed["down_mbps"] = struct{}{}
	case "tuic":
		allowed["uuid"] = struct{}{}
		allowed["password"] = struct{}{}
		allowed["tls"] = struct{}{}
		allowed["congestion_control"] = struct{}{}
		allowed["udp_relay_mode"] = struct{}{}
		allowed["zero_rtt_handshake"] = struct{}{}
	case "socks":
		allowed["username"] = struct{}{}
		allowed["password"] = struct{}{}
		allowed["version"] = struct{}{}
	case "http", "https":
		allowed["username"] = struct{}{}
		allowed["password"] = struct{}{}
		allowed["tls"] = struct{}{}
	default:
		return false
	}
	return singBoxMappingHasOnlyFields(outbound, allowed)
}

func singBoxMappingHasOnlyFields(mapping *yaml.Node, allowed map[string]struct{}) bool {
	for index := 0; index+1 < len(mapping.Content); index += 2 {
		key := mapping.Content[index]
		if key.Kind != yaml.ScalarNode {
			return false
		}
		if _, ok := allowed[key.Value]; !ok {
			return false
		}
	}
	return true
}

func appendSingBoxOutput(output *bytes.Buffer, proxyURL string, maxSize int) bool {
	if output.Len()+len(proxyURL)+1 > maxSize {
		return false
	}
	output.WriteString(proxyURL)
	output.WriteByte('\n')
	return true
}

func hasSingBoxPlaceholder(node *yaml.Node) bool {
	if node.Kind == yaml.ScalarNode && strings.Contains(node.Value, "${") {
		return true
	}
	for _, child := range node.Content {
		if hasSingBoxPlaceholder(child) {
			return true
		}
	}
	return false
}

func buildSingBoxProxyURL(outbound singBoxOutbound) (string, bool) {
	server := strings.TrimSpace(outbound.Server)
	address := strings.TrimSpace(outbound.Address)
	if server != "" && address != "" && server != address {
		return "", false
	}
	if server == "" {
		server = address
	}
	if !isSingBoxPublicServer(server) {
		return "", false
	}

	port := int(outbound.ServerPort)
	if port != 0 && outbound.Port != 0 && port != int(outbound.Port) {
		return "", false
	}
	if port == 0 {
		port = int(outbound.Port)
	}
	if port < 1 || port > 65535 {
		return "", false
	}

	normalizedType := strings.ToLower(outbound.Type)
	if normalizedType == "" {
		return "", false
	}
	needsReality := normalizedType == "vless" || normalizedType == "trojan"
	tlsOptions, ok := parseSingBoxTLS(outbound.TLS, needsReality)
	if !ok {
		return "", false
	}

	proxy := ClashProxy{
		Name:              outbound.Tag,
		Server:            server,
		Port:              FlexPort(port),
		Password:          outbound.Password,
		Username:          outbound.Username,
		UUID:              outbound.UUID,
		AlterID:           outbound.AlterID,
		Cipher:            outbound.Security,
		Flow:              outbound.Flow,
		PacketEncoding:    outbound.PacketEncoding,
		TLS:               tlsOptions.enabled,
		SNI:               tlsOptions.serverName,
		ClientFingerprint: tlsOptions.fingerprint,
		ALPN:              tlsOptions.alpn,
		AllowInsecure:     tlsOptions.insecure,
		RealityOpts:       tlsOptions.reality,
	}
	if proxy.AlterID < 0 {
		return "", false
	}
	if outbound.Transport != nil {
		network, wsOpts, grpcOpts, h2Opts, valid := singBoxTransportOptions(outbound.Transport)
		if !valid {
			return "", false
		}
		proxy.Network = network
		proxy.WSOpts = wsOpts
		proxy.GRPCOpts = grpcOpts
		proxy.H2Opts = h2Opts
	}

	switch normalizedType {
	case "shadowsocks", "ss":
		if outbound.Transport != nil || outbound.Username != "" || outbound.UUID != "" ||
			outbound.AlterID != 0 || outbound.Flow != "" || outbound.PacketEncoding != "" || outbound.Version != "" ||
			outbound.Security != "" || outbound.Obfs != nil || outbound.CongestionControl != "" || outbound.UDPRelayMode != "" ||
			outbound.ZeroRTTHandshake || outbound.UpMbps != 0 || outbound.DownMbps != 0 ||
			tlsOptions.enabled || tlsOptions.serverName != "" || tlsOptions.insecure ||
			len(tlsOptions.alpn) > 0 || tlsOptions.fingerprint != "" || tlsOptions.reality != nil {
			return "", false
		}
		proxy.Type = "ss"
		proxy.Cipher = outbound.Method
		if proxy.Cipher == "" || proxy.Password == "" {
			return "", false
		}
		return buildProxyURL(proxy), true
	case "vmess":
		if outbound.Password != "" || outbound.Username != "" || outbound.Flow != "" ||
			outbound.Obfs != nil || outbound.CongestionControl != "" || outbound.UDPRelayMode != "" ||
			outbound.ZeroRTTHandshake || outbound.UpMbps != 0 || outbound.DownMbps != 0 ||
			!isSingBoxPacketEncoding(outbound.PacketEncoding) {
			return "", false
		}
		proxy.Type = "vmess"
		if proxy.UUID == "" || proxy.RealityOpts != nil {
			return "", false
		}
		return buildProxyURL(proxy), true
	case "vless":
		if outbound.Password != "" || outbound.Username != "" || outbound.Method != "" ||
			outbound.Security != "" || outbound.AlterID != 0 || outbound.Version != "" ||
			outbound.Obfs != nil || outbound.CongestionControl != "" || outbound.UDPRelayMode != "" ||
			outbound.ZeroRTTHandshake || outbound.UpMbps != 0 || outbound.DownMbps != 0 ||
			!isSingBoxPacketEncoding(outbound.PacketEncoding) {
			return "", false
		}
		proxy.Type = "vless"
		if proxy.UUID == "" {
			return "", false
		}
		return buildProxyURL(proxy), true
	case "trojan":
		if outbound.Username != "" || outbound.UUID != "" || outbound.Method != "" ||
			outbound.Security != "" || outbound.AlterID != 0 || outbound.Version != "" ||
			outbound.Flow != "" || outbound.PacketEncoding != "" || outbound.Obfs != nil || outbound.CongestionControl != "" ||
			outbound.UDPRelayMode != "" || outbound.ZeroRTTHandshake || outbound.UpMbps != 0 || outbound.DownMbps != 0 ||
			!tlsOptions.enabled {
			return "", false
		}
		proxy.Type = "trojan"
		if proxy.Password == "" {
			return "", false
		}
		return buildProxyURL(proxy), true
	case "hysteria2":
		if outbound.Transport != nil || outbound.Username != "" || outbound.UUID != "" ||
			outbound.Method != "" || outbound.Security != "" || outbound.AlterID != 0 ||
			outbound.Version != "" || outbound.Flow != "" || outbound.PacketEncoding != "" || outbound.CongestionControl != "" ||
			outbound.UDPRelayMode != "" || outbound.ZeroRTTHandshake {
			return "", false
		}
		return buildSingBoxHysteria2URL(outbound, server, port, tlsOptions)
	case "tuic":
		if outbound.Transport != nil || outbound.Username != "" || outbound.Method != "" ||
			outbound.Security != "" || outbound.AlterID != 0 || outbound.Version != "" ||
			outbound.Flow != "" || outbound.PacketEncoding != "" || outbound.Obfs != nil || outbound.UpMbps != 0 || outbound.DownMbps != 0 {
			return "", false
		}
		return buildSingBoxTUICURL(outbound, server, port, tlsOptions)
	case "socks":
		if outbound.Transport != nil || outbound.UUID != "" || outbound.Method != "" ||
			outbound.Security != "" || outbound.AlterID != 0 || outbound.Flow != "" || outbound.PacketEncoding != "" ||
			outbound.Obfs != nil || outbound.CongestionControl != "" || outbound.UDPRelayMode != "" ||
			outbound.ZeroRTTHandshake || outbound.UpMbps != 0 || outbound.DownMbps != 0 ||
			tlsOptions.enabled || tlsOptions.serverName != "" || tlsOptions.insecure ||
			len(tlsOptions.alpn) > 0 || tlsOptions.fingerprint != "" || tlsOptions.reality != nil ||
			(outbound.Password != "" && outbound.Username == "") {
			return "", false
		}
		switch outbound.Version {
		case "", "5":
			proxy.Type = "socks5"
		case "4":
			proxy.Type = "socks4"
		default:
			return "", false
		}
		return buildProxyURL(proxy), true
	case "http", "https":
		if outbound.Transport != nil || outbound.UUID != "" || outbound.Method != "" ||
			outbound.Security != "" || outbound.AlterID != 0 || outbound.Flow != "" || outbound.PacketEncoding != "" ||
			outbound.Obfs != nil || outbound.CongestionControl != "" || outbound.UDPRelayMode != "" ||
			outbound.ZeroRTTHandshake || outbound.UpMbps != 0 || outbound.DownMbps != 0 ||
			tlsOptions.reality != nil || tlsOptions.insecure || len(tlsOptions.alpn) > 0 ||
			tlsOptions.fingerprint != "" ||
			(tlsOptions.serverName != "" && !strings.EqualFold(tlsOptions.serverName, server)) ||
			(outbound.Password != "" && outbound.Username == "") {
			return "", false
		}
		if normalizedType == "https" && !tlsOptions.enabled {
			return "", false
		}
		if tlsOptions.enabled || normalizedType == "https" {
			proxy.Type = "https"
		} else {
			proxy.Type = "http"
		}
		return buildProxyURL(proxy), true
	default:
		return "", false
	}
}

func isSingBoxPacketEncoding(encoding string) bool {
	return encoding == "" || encoding == "xudp" || encoding == "packetaddr"
}

func isSingBoxPublicServer(server string) bool {
	if server == "" || strings.ContainsAny(server, "/?#@ \t\r\n") {
		return false
	}
	host := strings.TrimSuffix(strings.ToLower(server), ".")
	if host == "localhost" || strings.HasSuffix(host, ".localhost") || strings.HasSuffix(host, ".local") {
		return false
	}
	if ip := net.ParseIP(server); ip != nil {
		return isPublicIP(ip)
	}
	return !isIPLiteralCandidate(server)
}

func parseSingBoxTLS(config *singBoxTLS, allowReality bool) (singBoxTLSOptions, bool) {
	if config == nil {
		return singBoxTLSOptions{}, true
	}
	options := singBoxTLSOptions{
		enabled:    config.Enabled,
		serverName: config.ServerName,
		insecure:   config.Insecure,
		alpn:       []string(config.ALPN),
	}
	if config.UTLS != nil {
		if config.UTLS.Enabled {
			if config.UTLS.Fingerprint == "" {
				return singBoxTLSOptions{}, false
			}
			options.fingerprint = config.UTLS.Fingerprint
		} else if config.UTLS.Fingerprint != "" {
			return singBoxTLSOptions{}, false
		}
	}
	if config.Reality != nil {
		if config.Reality.Enabled {
			if !allowReality || !config.Enabled || config.Reality.PublicKey == "" {
				return singBoxTLSOptions{}, false
			}
			options.reality = &ClashRealityOpts{
				PublicKey: config.Reality.PublicKey,
				ShortID:   config.Reality.ShortID,
			}
		} else if config.Reality.PublicKey != "" || config.Reality.ShortID != "" {
			return singBoxTLSOptions{}, false
		}
	}
	if !config.Enabled && (config.ServerName != "" || config.Insecure || len(config.ALPN) > 0 ||
		options.fingerprint != "" || options.reality != nil) {
		return singBoxTLSOptions{}, false
	}
	for _, protocol := range options.alpn {
		if strings.TrimSpace(protocol) == "" {
			return singBoxTLSOptions{}, false
		}
	}
	return options, true
}

func singBoxTransportOptions(transport *singBoxTransport) (string, *ClashWSOpts, *ClashGRPCOpts, *ClashH2Opts, bool) {
	switch strings.ToLower(transport.Type) {
	case "", "tcp":
		if transport.Path != "" || transport.Method != "" || len(transport.Host) > 0 ||
			len(transport.Headers) > 0 || transport.ServiceName != "" {
			return "", nil, nil, nil, false
		}
		return "tcp", nil, nil, nil, true
	case "ws":
		if transport.Method != "" || len(transport.Host) > 0 || transport.ServiceName != "" {
			return "", nil, nil, nil, false
		}
		var host string
		for key, value := range transport.Headers {
			if !strings.EqualFold(key, "host") || host != "" {
				return "", nil, nil, nil, false
			}
			host = value
		}
		return "ws", &ClashWSOpts{
			Path:    transport.Path,
			Headers: ClashWSHeaders{Host: host},
		}, nil, nil, true
	case "grpc":
		if transport.Path != "" || transport.Method != "" || len(transport.Host) > 0 || len(transport.Headers) > 0 {
			return "", nil, nil, nil, false
		}
		return "grpc", nil, &ClashGRPCOpts{ServiceName: transport.ServiceName}, nil, true
	case "http":
		if len(transport.Headers) > 0 || transport.ServiceName != "" ||
			(transport.Method != "" && !strings.EqualFold(transport.Method, "GET")) ||
			len(transport.Host) > 1 {
			return "", nil, nil, nil, false
		}
		return "http", nil, nil, &ClashH2Opts{
			Path: transport.Path,
			Host: []string(transport.Host),
		}, true
	default:
		return "", nil, nil, nil, false
	}
}

func buildSingBoxHysteria2URL(outbound singBoxOutbound, server string, port int, tlsOptions singBoxTLSOptions) (string, bool) {
	if outbound.Password == "" || !tlsOptions.enabled || tlsOptions.reality != nil ||
		outbound.Username != "" || outbound.UUID != "" {
		return "", false
	}
	query := url.Values{}
	if tlsOptions.serverName != "" {
		query.Set("sni", tlsOptions.serverName)
	}
	if tlsOptions.insecure {
		query.Set("insecure", "1")
	}
	if tlsOptions.fingerprint != "" {
		query.Set("fp", tlsOptions.fingerprint)
	}
	if len(tlsOptions.alpn) > 0 {
		query.Set("alpn", strings.Join(tlsOptions.alpn, ","))
	}
	if outbound.Obfs != nil {
		if outbound.Obfs.Type != "salamander" || outbound.Obfs.Password == "" {
			return "", false
		}
		query.Set("obfs", outbound.Obfs.Type)
		query.Set("obfs-password", outbound.Obfs.Password)
	}
	if outbound.UpMbps < 0 || outbound.DownMbps < 0 {
		return "", false
	}
	if outbound.UpMbps > 0 {
		query.Set("upmbps", strconv.Itoa(outbound.UpMbps))
	}
	if outbound.DownMbps > 0 {
		query.Set("downmbps", strconv.Itoa(outbound.DownMbps))
	}
	return singBoxURL("hy2", outbound.Password, "", server, port, query, outbound.Tag), true
}

func buildSingBoxTUICURL(outbound singBoxOutbound, server string, port int, tlsOptions singBoxTLSOptions) (string, bool) {
	if outbound.UUID == "" || outbound.Password == "" || !tlsOptions.enabled ||
		tlsOptions.reality != nil || outbound.Username != "" {
		return "", false
	}
	query := url.Values{}
	if tlsOptions.serverName != "" {
		query.Set("sni", tlsOptions.serverName)
	}
	if tlsOptions.insecure {
		query.Set("allow_insecure", "1")
	}
	if tlsOptions.fingerprint != "" {
		query.Set("fp", tlsOptions.fingerprint)
	}
	if len(tlsOptions.alpn) > 0 {
		query.Set("alpn", strings.Join(tlsOptions.alpn, ","))
	}
	if outbound.CongestionControl != "" {
		query.Set("congestion_control", outbound.CongestionControl)
	}
	if outbound.UDPRelayMode != "" {
		query.Set("udp_relay_mode", outbound.UDPRelayMode)
	}
	if outbound.ZeroRTTHandshake {
		query.Set("zero_rtt_handshake", "1")
	}
	return singBoxURL("tuic", outbound.UUID, outbound.Password, server, port, query, outbound.Tag), true
}

func singBoxURL(scheme, username, password, server string, port int, query url.Values, tag string) string {
	user := url.User(username)
	if password != "" {
		user = url.UserPassword(username, password)
	}
	proxyURL := &url.URL{
		Scheme:   scheme,
		User:     user,
		Host:     hostPort(server, port),
		RawQuery: query.Encode(),
		Fragment: tag,
	}
	return proxyURL.String()
}

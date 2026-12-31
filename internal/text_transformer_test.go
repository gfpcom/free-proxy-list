package internal

import (
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestFromText(t *testing.T) {
	tests := []struct {
		name  string
		input string
		want  string
	}{
		{
			name:  "whitespace-separated URIs on one line",
			input: "http://202.61.204.51:80 http://80.74.54.148:3128 http://37.187.74.125:80",
			want:  "http://202.61.204.51:80\nhttp://80.74.54.148:3128\nhttp://37.187.74.125:80\n",
		},
		{
			name:  "colon endpoints and mixed lines",
			input: "202.61.204.51:80\t80.74.54.148:3128\nhttp://37.187.74.125:8080 socks5://8.8.8.8:1080",
			want:  "202.61.204.51:80\n80.74.54.148:3128\nhttp://37.187.74.125:8080\nsocks5://8.8.8.8:1080\n",
		},
		{
			name: "comment lines and inline comments with proxy-looking text",
			input: "# old list http://1.1.1.1:80\n" +
				"; another note 2.2.2.2:8080\n" +
				"// https://3.3.3.3:443\n" +
				"http://202.61.204.51:80 # keep this one, ignore http://9.9.9.9:80\n" +
				"80.74.54.148:3128 ; inline comment http://8.8.4.4:80",
			want: "http://202.61.204.51:80\n80.74.54.148:3128\n",
		},
		{
			name: "labels punctuation malformed and prohibited records are skipped",
			input: "Proxy List: http://202.61.204.51:80, (http://80.74.54.148:3128) " +
				"\"http://37.187.74.125:80\" '8.8.8.8:1080' " +
				"http://127.0.0.1:80 http://10.0.0.1:8080 192.168.1.1:8080 " +
				"http://202.61.204.51:99999 8.8.8.8:abc ftp://8.8.8.8:21 " +
				"not-a-proxy http://[broken https://8.8.8.8:",
			want: "http://202.61.204.51:80\nhttp://80.74.54.148:3128\nhttp://37.187.74.125:80\n8.8.8.8:1080\n",
		},
		{
			name:  "duplicates and normalized port forms are deduplicated",
			input: "202.61.204.51:80 202.61.204.51:080 http://202.61.204.51:80 http://202.61.204.51:80",
			want:  "202.61.204.51:80\nhttp://202.61.204.51:80\n",
		},
		{
			name:  "IPv6 endpoint and URI fragment are preserved",
			input: "[2001:4860:4860::8888]:8080 vless://user@202.61.204.51:443?type=tcp#my-node",
			want:  "[2001:4860:4860::8888]:8080\nvless://user@202.61.204.51:443?type=tcp#my-node\n",
		},
		{
			name:  "empty and whitespace-only feeds produce no lines",
			input: "  \n\t\r\n ; comment only\n",
			want:  "",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := string(FromText([]byte(tt.input), ""))
			require.Equal(t, tt.want, got)
		})
	}
}

func TestFromTextLimits(t *testing.T) {
	require.Nil(t, FromText(nil, ""))
	require.Nil(t, FromText(make([]byte, maxTextInputBytes+1), ""))

	var oversizedToken strings.Builder
	oversizedToken.WriteString("http://202.61.204.51:80 ")
	oversizedToken.WriteString("x")
	for i := 0; i < maxTextTokenBytes; i++ {
		oversizedToken.WriteByte('a')
	}
	oversizedToken.WriteString(" http://80.74.54.148:3128")
	require.Equal(t, "http://202.61.204.51:80\nhttp://80.74.54.148:3128\n",
		string(FromText([]byte(oversizedToken.String()), "")))

	var many strings.Builder
	count := 0
	for a := 0; a < 256 && count < maxTextRecords+10; a++ {
		for b := 0; b < 256 && count < maxTextRecords+10; b++ {
			for c := 1; c < 255 && count < maxTextRecords+10; c++ {
				fmt.Fprintf(&many, "202.%d.%d.%d:80 ", a, b, c)
				count++
			}
		}
	}
	lines := strings.Split(strings.TrimSuffix(string(FromText([]byte(many.String()), "")), "\n"), "\n")
	require.Len(t, lines, maxTextRecords)
	require.Equal(t, "202.0.0.1:80", lines[0])
}

func TestFromTextRegisteredAndEndToEnd(t *testing.T) {
	transformer, _ := GetTransformer("text")
	require.NotNil(t, transformer)

	feed := transformer([]byte("# batch\n202.61.204.51:80 http://80.74.54.148:3128 # tail http://9.9.9.9:80"), "")
	require.Equal(t, "202.61.204.51:80\nhttp://80.74.54.148:3128\n", string(feed))

	originalDB := db
	db = make(map[string]*Proxy)
	defer func() { db = originalDB }()

	count := saveTransformedProxies("http", feed, ParseProxyURL)
	require.Equal(t, 2, count)
	require.Len(t, db, 2)
}

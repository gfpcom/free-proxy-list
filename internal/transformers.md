# Transformer Reference

Transformers convert a downloaded source response into proxy lines before the configured parser runs. Source entries use this format:

```text
<url>,<transformer>[:<options>],<parser>
```

The transformer and parser are optional. The default transformer is raw (unchanged bytes); the default parser is `ParseProxyURL`. The loader substitutes date/time URL tokens before fetching the source.

## `Split` parser

Parses delimited fields using a configured separator and zero-based host and port column indexes. `comma`, `space` (one or more whitespace characters), and `tab` are recognized separator names; any other single character can be used directly. Other columns are ignored, and the selected endpoint is validated and assigned the protocol of the configured source file.

```text
https://example.net/proxies.csv,,Split:separator=comma;host=0;port=1
https://example.net/proxies.txt,,Split:separator=space;host=0;port=1
```

## `raw`

Returns the response body unchanged. It is the default when the transformer column is omitted. Unknown transformer names also fall back to raw, so misspellings do not currently produce a configuration error.

```text
https://example.net/proxies.txt
```

## `mtproto`

Extracts Telegram MTProto proxy links from text or HTML-like feed responses. It recognizes `tg://proxy`, `https://t.me/proxy`, and `https://telegram.me/proxy` links and emits one link per line, so feeds that put several records on one line can be parsed. The source protocol should be `tg`; the parser validates the server, port, and supported secret formats, rejects private IP addresses, then stores each record as a `tg://proxy` URI.

```text
https://example.net/telegram-proxies.txt,mtproto
```

For feeds that provide one `host:port:secret` record per line instead of a Telegram URI, use the `MTProto` parser in a `tg` source. It assembles the URI and delegates validation and canonicalization to the standard MTProto URI parser; malformed records, invalid ports or secrets, and private IP servers are rejected.

```text
https://example.net/mtproto-records.txt,,MTProto
```

## `text`

Extracts proxy candidates from plain-text feeds whose records are separated by whitespace rather than newlines, optionally with comment-prefixed lines and labels. It splits each line on whitespace, strips surrounding punctuation, skips comment lines (`#`, `;`, `//`) and inline comments, and emits one validated, deduplicated candidate per line so the configured parser can normalize it. Supported standard proxy URIs are preserved as-is, while untyped `IP:PORT` endpoints keep the existing `ColonURL` semantics. Loopback, private, link-local, unspecified, and `localhost`/`.local` hosts, malformed values, invalid ports, and duplicates are skipped. Input is limited to 8 MiB, single candidates to 2 KiB, and output to 100,000 records.

```text
https://example.net/proxies.txt,text
```

Pair it with the `ColonURL` parser for untyped `IP:PORT` feeds:

```text
https://example.net/proxies.txt,text,ColonURL
```

## `base64`

Decodes the entire response using standard Base64. If decoding fails, it returns the original bytes unchanged, which will normally result in parser rejection. Base64URL and recursive decoding are not supported.

```text
https://example.net/subscription.txt,base64
```

## `json`

Maps records in a JSON response to proxy URI lines. Options are semicolon-separated `key=value` pairs. `path` selects records; use `$` for the root, `.field` for object properties, `[N]` for an array index, and `[*]` to select every array item. Field mappings are relative to each selected record and support the same property/index selectors.

Map an existing URI field or a single record that is already an `IP:PORT` endpoint:

```text
https://example.net/proxies.json,json:path=$[*];uri=proxy
https://example.net/http.json,json:path=$.proxies[*];endpoint=$
```

For MTProto feeds, map a URI field or assemble the Telegram link from its server, port, and secret fields. MTProto records are validated by the standard parser and emitted as canonical `tg://proxy` URIs:

```text
https://example.net/mtproto.json,json:path=$[*];uri=link
https://example.net/mtproto.json,json:path=$[*];server=server;port=port;secret=secret
```

Or assemble an endpoint from record fields. If `scheme` is omitted, the configured source protocol is supplied by the normal parser:

```text
https://example.net/proxies.json,json:path=$.data.proxies[*];scheme=protocol;host=ip;port=port
https://example.net/http-proxies.json,json:path=$[*];host=ip;port=port
https://example.net/country-groups.json,json:path=$.countries.*[*];scheme=protocol;host=ip;port=port
```

Paths support object fields, numeric array indexes, array wildcards (`[*]`), and object-value wildcards (`.*`). Object wildcard values are visited in sorted key order. Exactly one mapping is required: `uri`, `endpoint`, `host` plus `port` and an optional `scheme`, or MTProto `server`, `port`, and `secret`. URI, endpoint, host, scheme, server, and secret fields must be strings; endpoints must be valid `IP:PORT` values. Ports may be integer JSON numbers or digit-only strings from 1 through 65535. MTProto URIs are validated and canonicalized by the standard parser. Records with missing or invalid values are skipped, and duplicate output lines are removed. Invalid transformer options fail source validation. JSON is limited to 100,000 selected records; malformed or trailing JSON produces no output.

## `clash`

Reads a Clash YAML document and converts its `proxies` entries into proxy URI lines. It supports `http`, `https`, `socks4`, `socks5`, `ss`, `vmess`, `vless`, and `trojan`. Invalid entries and unsupported types are skipped. The converter maps supported TLS, Reality, SNI, fingerprint, WebSocket, gRPC, and HTTP/2 fields. Ports must be integers from 1 through 65535.

```text
https://example.net/config.yaml,clash
```

## `singbox`

Reads a Sing-box JSON or YAML configuration and converts supported entries from its top-level `outbounds` array into proxy URI lines. It supports `shadowsocks`/`ss`, `vmess`, `vless`, `trojan`, `hysteria2`, `tuic`, `socks`, and representable `http`/`https` outbounds. `inbounds`, routing groups, templates, unresolved `${...}` values, unsupported outbound types, and records whose options cannot be represented without losing meaning are excluded. Supported TLS/SNI, uTLS fingerprint, Reality, ALPN, WebSocket, HTTP, gRPC, packet encoding, and protocol-specific Hysteria2/TUIC options are preserved. Private, loopback, link-local, and unspecified IP literals, plus `localhost` and `.local` names, are rejected. The transformer accepts no options and selects at most 100,000 outbounds.

```text
https://example.net/sing-box.json,singbox
https://example.net/sing-box.yaml,singbox
```

## `link`

Finds HTTP(S) links in the response, optionally selects links by a case-sensitive substring, fetches each unique child URL, transforms its body, and combines the results. It is intended for index pages or README files linking to actual feed files.

```text
https://example.net/README.md,link:base64-fn0618
```

In this example, only links containing `fn0618` are fetched, and each child response is decoded with `base64` before merging. Other examples:

```text
https://example.net/index.html,link:clash-provider
https://example.net/index.html,link:fn0618
```

The first applies the `clash` transformer to matching children; the second uses raw child bodies and filters links by `fn0618`. The child transformer name is separated from its keyword with `-`.

At most 32 unique child links are fetched. Only public HTTP(S) targets are allowed; unsafe redirect destinations are rejected. A failed child fetch is skipped without discarding other results.

## `list`

Reads a plain-text source list with one HTTP(S) URL per line, downloads each unique URL, transforms each response, and combines the results. Blank lines and lines beginning with `#` are ignored. Use this for source lists whose entries point to proxy subscriptions instead of containing proxy records themselves. Specify the child transformer after `list:`:

```text
https://example.net/clash-subscriptions.txt,list:clash
```

This downloads the listed subscriptions, converts each Clash YAML response to proxy URI lines, and lets the configured parser process the merged output. `list:base64` can be used for Base64-encoded child feeds; omitting the option leaves child responses unchanged. The same 32-URL fan-out, public HTTP(S) target, redirect, and failure limits as `link` apply.

## `curl`

`curl` uses `curl_chrome116` from curl-impersonate for both the root page and child-page requests. Install it on Linux with:

```sh
make install-curl-impersonate
```

The executable can be selected with `CURL_IMPERSONATE_BIN`. Otherwise the program checks `PATH`, then `~/.local/bin/curl_chrome116`.

`curl` accepts an optional built-in protocol finder. If omitted, the `uri` finder is used:

```text
https://example.net/,curl:<finder>;<options>
```

### URI finder

The default `uri` finder searches HTML/text bytes for supported proxy URI schemes, including MTProto `tg://proxy` links. It supports a depth, an optional link URL substring selector, and an optional scheme filter:

```text
https://openkeys.net/,curl:1-/key/-vless
https://example.net/,curl:1-/servers/-ss+trojan+vless
```

Depth `0` scans the root response. Depth `1` scans matching child links selected from `a[href]`, `link[href]`, and `iframe[src]`; relative links are resolved against the page URL. The selector match is case-insensitive. A final suffix filters schemes, joined with `+`; without a suffix, all recognized proxy schemes are searched. Recognized schemes include `socks`, `socks4`, `socks4a`, `socks5`, `socks5a`, `socks5h`, `tg`, `ss`, `ssr`, `vmess`, `vless`, `trojan`, `hy`, `hy2`, `hysteria`, `hysteria2`, `tuic`, `wireguard`, and `anytls`. `http` and `https` may be selected explicitly.

The crawler automatically follows detected pagination links for both the root page and fetched child pages. It recognizes `rel="next"`, common next-page classes/labels, numbered links in pagination/navigation containers, numeric `page`, `p`, or `paged` query parameters, and `/page/<number>` paths. Pagination is followed even at depth `0`; depth controls ordinary child-link fetching. Duplicate page URLs are fetched once.

### DOM finder

Use `dom` when a proxy record is split across elements instead of containing a ready-made URI. The finder chooses rows, extracts configured fields from within each row, then fills a URI template.

Options are semicolon-separated `key=value` pairs. `row`, `template`, and at least one field are required. Field names are identifiers and are referenced as `{field}` in the template. Each field value is read from the selected element's text; add `@attribute` to read an HTML attribute instead.

| Option | Meaning |
| --- | --- |
| `row` | CSS selector for each record. Required. |
| `template` | URI template, such as `{protocol}://{host}:{port}`. Required. |
| `depth` | `0` for the root page (default), `1` to also fetch selector-matched child links. Pagination is followed automatically at either depth. |
| `links` | Case-insensitive substring for child link URLs; required when `depth=1`. |
| other keys | Field name and CSS selector, optionally followed by `@attribute`. |

Example for the mixed-protocol table on freeproxylist.ru:

```text
https://freeproxylist.ru/en/?page=1,curl:dom;row=tbody.table-proxy-list tr;protocol=td:nth-child(4);host=th.tblport;port=td.tblport;template={protocol}://{host}:{port}
```

An attribute-based field can be configured as `host=.host@data-ip`. The protocol/scheme field is lowercased. Rows with missing fields are skipped; assembled URLs are deduplicated. CSS selectors and template placeholders are validated before scanning. Processing is limited to 1,000 rows across fetched pages.

### Curl safety limits

The crawler supports at most depth `1`, follows at most 32 unique pages, uses connection/request timeouts, and allows HTTP(S) only. Public-address checks apply before requests and at each redirect; private, loopback, link-local, and unspecified targets are rejected. The root source URL and every child page use curl-impersonate.

## Adding a transformer or finder

Register byte transformations in the `Transformers` map. `curl` protocol finders use the `ProtocolFinder` signature:

```go
type ProtocolFinder func(data []byte, options, sourceURL string) []byte
```

Register a finder with `RegisterProtocolFinder`. A finder should validate its settings, bound its work, and return newline-separated proxy URI candidates for the standard parser.

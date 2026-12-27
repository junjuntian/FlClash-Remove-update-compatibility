package main

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"image"
	"image/color"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/makiuchi-d/gozxing"
	multiqr "github.com/makiuchi-d/gozxing/multi/qrcode"
	"github.com/makiuchi-d/gozxing/qrcode"
	"github.com/metacubex/mihomo/common/convert"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/config"
	_ "golang.org/x/image/bmp"
	_ "golang.org/x/image/webp"
)

var qrPreferredPrefixes = []string{
	"anytls://",
	"clash://",
	"clashmeta://",
	"flclash://",
	"sub://",
	"https://",
	"http://",
}

func handleDecodeQrCode(path string) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return "", err
	}

	if res := tryDecodeQrStrategies(img); res != "" {
		return res, nil
	}

	bounds := img.Bounds()
	maxDim := bounds.Dx()
	if bounds.Dy() > maxDim {
		maxDim = bounds.Dy()
	}
	if maxDim > 1800 {
		scaled := resizeNearest(img, float64(1600)/float64(maxDim))
		if res := tryDecodeQrStrategies(scaled); res != "" {
			return res, nil
		}
	} else if maxDim > 0 && maxDim < 400 {
		scaled := resizeNearest(img, 2.0)
		if res := tryDecodeQrStrategies(scaled); res != "" {
			return res, nil
		}
	}

	if res := tryDecodeQrStrategies(invertGray(img)); res != "" {
		return res, nil
	}

	return "", nil
}

func tryDecodeQrStrategies(img image.Image) string {
	src := gozxing.NewLuminanceSourceFromImage(img)
	hints := map[gozxing.DecodeHintType]any{
		gozxing.DecodeHintType_TRY_HARDER:    true,
		gozxing.DecodeHintType_CHARACTER_SET: "UTF-8",
	}

	bitmaps := []*gozxing.BinaryBitmap{}
	if b, err := gozxing.NewBinaryBitmap(gozxing.NewHybridBinarizer(src)); err == nil {
		bitmaps = append(bitmaps, b)
	}
	if b, err := gozxing.NewBinaryBitmap(gozxing.NewGlobalHistgramBinarizer(src)); err == nil {
		bitmaps = append(bitmaps, b)
	}

	reader := qrcode.NewQRCodeReader()
	for _, bmp := range bitmaps {
		if res, err := reader.Decode(bmp, hints); err == nil && res != nil {
			if text := strings.TrimSpace(res.GetText()); text != "" {
				return text
			}
		}
	}

	multiReader := multiqr.NewQRCodeMultiReader()
	for _, bmp := range bitmaps {
		results, err := multiReader.DecodeMultiple(bmp, hints)
		if err != nil || len(results) == 0 {
			continue
		}
		if picked := pickQrResult(results); picked != "" {
			return picked
		}
	}
	return ""
}

func pickQrResult(results []*gozxing.Result) string {
	first := ""
	for _, r := range results {
		if r == nil {
			continue
		}
		text := strings.TrimSpace(r.GetText())
		if text == "" {
			continue
		}
		if first == "" {
			first = text
		}
		lower := strings.ToLower(text)
		for _, prefix := range qrPreferredPrefixes {
			if strings.HasPrefix(lower, prefix) {
				return text
			}
		}
	}
	return first
}

func invertGray(src image.Image) image.Image {
	b := src.Bounds()
	dst := image.NewGray(image.Rect(0, 0, b.Dx(), b.Dy()))
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			g := color.GrayModel.Convert(src.At(x, y)).(color.Gray)
			dst.SetGray(x-b.Min.X, y-b.Min.Y, color.Gray{Y: 255 - g.Y})
		}
	}
	return dst
}

func resizeNearest(src image.Image, scale float64) image.Image {
	b := src.Bounds()
	nw := int(float64(b.Dx()) * scale)
	nh := int(float64(b.Dy()) * scale)
	if nw < 1 {
		nw = 1
	}
	if nh < 1 {
		nh = 1
	}
	dst := image.NewRGBA(image.Rect(0, 0, nw, nh))
	for y := 0; y < nh; y++ {
		sy := b.Min.Y + int(float64(y)/scale)
		if sy >= b.Max.Y {
			sy = b.Max.Y - 1
		}
		for x := 0; x < nw; x++ {
			sx := b.Min.X + int(float64(x)/scale)
			if sx >= b.Max.X {
				sx = b.Max.X - 1
			}
			dst.Set(x, y, src.At(sx, sy))
		}
	}
	return dst
}

func handleConvertSubscription(path string) (string, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	text := strings.TrimPrefix(string(raw), "\xef\xbb\xbf")
	text = strings.TrimSpace(text)
	if text == "" {
		return "", nil
	}

	if !strings.Contains(text, "://") {
		decoded, ok := decodeFlexibleBase64(text)
		if !ok || !strings.Contains(decoded, "://") {
			return "", nil
		}
		text = decoded
	}

	names := make(map[string]int, 64)
	proxies := make([]map[string]any, 0, 16)
	otherLines := make([]string, 0, 16)

	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(strings.TrimRight(line, "\r"))
		if line == "" {
			continue
		}
		lower := strings.ToLower(line)
		if strings.HasPrefix(lower, "anytls://") {
			if proxy, ok := parseAnyTLSLine(line, names); ok {
				proxies = append(proxies, proxy)
			}
			continue
		}
		if strings.Contains(line, "://") {
			otherLines = append(otherLines, line)
		}
	}

	if len(otherLines) > 0 {
		converted, err := convert.ConvertsV2Ray([]byte(strings.Join(otherLines, "\n")))
		if err == nil {
			for _, p := range converted {
				name, _ := p["name"].(string)
				p["name"] = uniqueNodeName(names, name)
				proxies = append(proxies, p)
			}
		}
	}

	if len(proxies) == 0 {
		return "", nil
	}

	nodeNames := make([]string, 0, len(proxies)+1)
	for _, p := range proxies {
		if n, ok := p["name"].(string); ok && n != "" {
			nodeNames = append(nodeNames, n)
		}
	}
	nodeNames = append(nodeNames, "DIRECT")

	doc := map[string]any{
		"mixed-port": 7890,
		"allow-lan":  false,
		"mode":       "rule",
		"log-level":  "info",
		"ipv6":       true,
		"proxies":    proxies,
		"proxy-groups": []map[string]any{
			{
				"name":    "PROXY",
				"type":    "select",
				"proxies": nodeNames,
			},
		},
		"rules": []string{
			"GEOIP,LAN,DIRECT,no-resolve",
			"GEOSITE,private,DIRECT",
			"GEOSITE,cn,DIRECT",
			"GEOIP,CN,DIRECT,no-resolve",
			"MATCH,PROXY",
		},
	}

	out, err := yaml.Marshal(doc)
	if err != nil {
		return "", err
	}
	if _, err := config.UnmarshalRawConfig(out); err != nil {
		return "", err
	}
	return string(out), nil
}

func decodeFlexibleBase64(input string) (string, bool) {
	cleaned := strings.NewReplacer("\r", "", "\n", "", "\t", "", " ", "").Replace(input)
	if cleaned == "" {
		return "", false
	}
	std := strings.NewReplacer("-", "+", "_", "/").Replace(cleaned)
	if rem := len(std) % 4; rem != 0 {
		std += strings.Repeat("=", 4-rem)
	}
	decoded, err := base64.StdEncoding.DecodeString(std)
	if err != nil {
		return "", false
	}
	return string(decoded), true
}

func parseAnyTLSLine(line string, names map[string]int) (map[string]any, bool) {
	parsed, err := url.Parse(line)
	if err != nil {
		return nil, false
	}
	host := parsed.Hostname()
	if host == "" {
		return nil, false
	}
	port := 443
	if portStr := parsed.Port(); portStr != "" {
		p, err := strconv.Atoi(portStr)
		if err != nil || p < 1 || p > 65535 {
			return nil, false
		}
		port = p
	}
	var password string
	if parsed.User != nil {
		if pw, ok := parsed.User.Password(); ok {
			password = pw
		} else {
			password = parsed.User.Username()
		}
	}
	if password == "" {
		return nil, false
	}
	query := parsed.Query()
	rawName := parsed.Fragment
	if rawName == "" {
		rawName = query.Get("remarks")
	}
	if rawName == "" {
		rawName = fmt.Sprintf("%s:%d", host, port)
	}
	name := uniqueNodeName(names, rawName)

	proxy := map[string]any{
		"name":     name,
		"type":     "anytls",
		"server":   host,
		"port":     port,
		"password": password,
		"udp":      true,
	}

	if sni := firstNonEmpty(query.Get("sni"), query.Get("peer")); sni != "" {
		proxy["sni"] = sni
	}
	if isTruthyQuery(query.Get("insecure")) || isTruthyQuery(query.Get("allowInsecure")) {
		proxy["skip-cert-verify"] = true
	}
	if alpnRaw := query.Get("alpn"); alpnRaw != "" {
		parts := strings.Split(alpnRaw, ",")
		alpn := make([]string, 0, len(parts))
		for _, part := range parts {
			if trimmed := strings.TrimSpace(part); trimmed != "" {
				alpn = append(alpn, trimmed)
			}
		}
		if len(alpn) > 0 {
			proxy["alpn"] = alpn
		}
	}
	if fp := firstNonEmpty(query.Get("fp"), query.Get("client-fingerprint")); fp != "" {
		proxy["client-fingerprint"] = fp
	}
	if certFp := firstNonEmpty(query.Get("hpkp"), query.Get("fingerprint"), query.Get("pcs")); certFp != "" {
		proxy["fingerprint"] = certFp
	}
	if udpRaw := strings.ToLower(strings.TrimSpace(query.Get("udp"))); udpRaw == "0" || udpRaw == "false" {
		proxy["udp"] = false
	}
	if isTruthyQuery(query.Get("tfo")) {
		proxy["tfo"] = true
	}
	for queryKey, yamlKey := range map[string]string{
		"idle_session_check_interval": "idle-session-check-interval",
		"idle_session_timeout":        "idle-session-timeout",
		"min_idle_session":            "min-idle-session",
	} {
		if v := strings.TrimSpace(query.Get(queryKey)); v != "" {
			if n, err := strconv.Atoi(v); err == nil {
				proxy[yamlKey] = n
			}
		}
	}
	return proxy, true
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if trimmed := strings.TrimSpace(v); trimmed != "" {
			return trimmed
		}
	}
	return ""
}

func isTruthyQuery(raw string) bool {
	lower := strings.ToLower(strings.TrimSpace(raw))
	return lower == "1" || lower == "true"
}

func uniqueNodeName(names map[string]int, raw string) string {
	base := strings.TrimSpace(raw)
	if base == "" {
		base = "Node"
	}
	if index, ok := names[base]; ok {
		index++
		names[base] = index
		return fmt.Sprintf("%s-%02d", base, index)
	}
	names[base] = 0
	return base
}

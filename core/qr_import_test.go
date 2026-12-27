package main

import (
	"encoding/base64"
	"encoding/binary"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/makiuchi-d/gozxing"
	"github.com/makiuchi-d/gozxing/qrcode"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/rules"
)

func makeQrImage(t *testing.T, content string, size int) image.Image {
	t.Helper()
	writer := qrcode.NewQRCodeWriter()
	matrix, err := writer.Encode(content, gozxing.BarcodeFormat_QR_CODE, size, size, nil)
	if err != nil {
		t.Fatalf("encode qr: %v", err)
	}
	return matrix
}

func savePNG(t *testing.T, path string, img image.Image) {
	t.Helper()
	f, err := os.Create(path)
	if err != nil {
		t.Fatalf("create png: %v", err)
	}
	defer f.Close()
	if err := png.Encode(f, img); err != nil {
		t.Fatalf("encode png: %v", err)
	}
}

func writeTestBMP(t *testing.T, path string, img image.Image) {
	t.Helper()
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	rowSize := w * 4
	pixSize := rowSize * h
	buf := make([]byte, 14+40+pixSize)
	buf[0], buf[1] = 'B', 'M'
	binary.LittleEndian.PutUint32(buf[2:6], uint32(len(buf)))
	binary.LittleEndian.PutUint32(buf[10:14], 54)
	binary.LittleEndian.PutUint32(buf[14:18], 40)
	binary.LittleEndian.PutUint32(buf[18:22], uint32(w))
	binary.LittleEndian.PutUint32(buf[22:26], uint32(-h))
	binary.LittleEndian.PutUint16(buf[26:28], 1)
	binary.LittleEndian.PutUint16(buf[28:30], 32)
	off := 54
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			c := color.NRGBAModel.Convert(img.At(x, y)).(color.NRGBA)
			buf[off] = c.B
			buf[off+1] = c.G
			buf[off+2] = c.R
			buf[off+3] = c.A
			off += 4
		}
	}
	if err := os.WriteFile(path, buf, 0o600); err != nil {
		t.Fatalf("write bmp: %v", err)
	}
}

func TestHandleDecodeQrCode(t *testing.T) {
	dir := t.TempDir()
	want := "anytls://p%40ss@example.com:8443/?sni=sni.example.com&insecure=1#HK%20Node"
	qr := makeQrImage(t, want, 320)

	t.Run("plain png", func(t *testing.T) {
		p := filepath.Join(dir, "plain.png")
		savePNG(t, p, qr)
		got, err := handleDecodeQrCode(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != want {
			t.Fatalf("got %q, want %q", got, want)
		}
	})

	t.Run("plain bmp", func(t *testing.T) {
		p := filepath.Join(dir, "plain.bmp")
		writeTestBMP(t, p, qr)
		got, err := handleDecodeQrCode(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != want {
			t.Fatalf("got %q, want %q", got, want)
		}
	})

	t.Run("embedded in 1920x1080 screenshot", func(t *testing.T) {
		canvas := image.NewRGBA(image.Rect(0, 0, 1920, 1080))
		draw.Draw(canvas, canvas.Bounds(), &image.Uniform{color.RGBA{240, 240, 240, 255}}, image.Point{}, draw.Src)
		draw.Draw(canvas, image.Rect(1400, 620, 1720, 940), qr, qr.Bounds().Min, draw.Src)
		p := filepath.Join(dir, "screen.png")
		savePNG(t, p, canvas)
		got, err := handleDecodeQrCode(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != want {
			t.Fatalf("got %q, want %q", got, want)
		}
	})

	t.Run("inverted dark mode qr", func(t *testing.T) {
		inv := invertGray(qr)
		p := filepath.Join(dir, "inv.png")
		savePNG(t, p, inv)
		got, err := handleDecodeQrCode(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != want {
			t.Fatalf("got %q, want %q", got, want)
		}
	})

	t.Run("blank image returns empty", func(t *testing.T) {
		canvas := image.NewRGBA(image.Rect(0, 0, 200, 200))
		draw.Draw(canvas, canvas.Bounds(), &image.Uniform{color.White}, image.Point{}, draw.Src)
		p := filepath.Join(dir, "blank.png")
		savePNG(t, p, canvas)
		got, err := handleDecodeQrCode(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if got != "" {
			t.Fatalf("got %q, want empty", got)
		}
	})

	t.Run("missing file returns error", func(t *testing.T) {
		if _, err := handleDecodeQrCode(filepath.Join(dir, "nope.png")); err == nil {
			t.Fatal("expected error for missing file")
		}
	})
}

func TestHandleConvertSubscription(t *testing.T) {
	dir := t.TempDir()

	t.Run("full anytls uri", func(t *testing.T) {
		p := filepath.Join(dir, "anytls.txt")
		uri := "anytls://secret%21@node.example.com:8443/?sni=tls.example.com&insecure=1&alpn=h2,http/1.1&fp=chrome&udp=1&tfo=1&idle_session_check_interval=30&idle_session_timeout=60&min_idle_session=2#HK%20Main"
		if err := os.WriteFile(p, []byte(uri), 0o600); err != nil {
			t.Fatal(err)
		}
		out, err := handleConvertSubscription(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		raw, err := config.UnmarshalRawConfig([]byte(out))
		if err != nil {
			t.Fatalf("invalid yaml: %v\n%s", err, out)
		}
		if len(raw.Proxy) != 1 {
			t.Fatalf("proxies len = %d, want 1", len(raw.Proxy))
		}
		if raw.Proxy[0]["name"] != "HK Main" || raw.Proxy[0]["port"] != 8443 || raw.Proxy[0]["password"] != "secret!" {
			t.Fatalf("unexpected proxy: %#v", raw.Proxy[0])
		}
	})

	t.Run("anytls default port 443", func(t *testing.T) {
		p := filepath.Join(dir, "anytls_default.txt")
		if err := os.WriteFile(p, []byte("anytls://pw@host.example.com?remarks=JP"), 0o600); err != nil {
			t.Fatal(err)
		}
		out, err := handleConvertSubscription(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		var doc map[string]any
		if err := yaml.Unmarshal([]byte(out), &doc); err != nil {
			t.Fatal(err)
		}
		proxies := doc["proxies"].([]any)
		first := proxies[0].(map[string]any)
		if first["port"] != 443 || first["name"] != "JP" {
			t.Fatalf("unexpected proxy: %#v", first)
		}
	})

	t.Run("base64 mixed subscription", func(t *testing.T) {
		sub := strings.Join([]string{
			"anytls://pw1@a.example.com:443#NodeA",
			"trojan://pw2@t.example.com:443?sni=t.example.com#NodeT",
			"vless://11111111-1111-1111-1111-111111111111@v.example.com:443?security=tls&type=tcp#NodeV",
		}, "\n")
		enc := base64.StdEncoding.EncodeToString([]byte(sub))
		p := filepath.Join(dir, "sub.txt")
		if err := os.WriteFile(p, []byte(enc), 0o600); err != nil {
			t.Fatal(err)
		}
		out, err := handleConvertSubscription(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		raw, err := config.UnmarshalRawConfig([]byte(out))
		if err != nil {
			t.Fatalf("invalid yaml: %v", err)
		}
		if len(raw.Proxy) != 3 {
			t.Fatalf("proxies len = %d, want 3", len(raw.Proxy))
		}
	})

	t.Run("invalid text returns empty", func(t *testing.T) {
		p := filepath.Join(dir, "bad.txt")
		if err := os.WriteFile(p, []byte("hello world"), 0o600); err != nil {
			t.Fatal(err)
		}
		out, err := handleConvertSubscription(p)
		if err != nil {
			t.Fatalf("unexpected err: %v", err)
		}
		if out != "" {
			t.Fatalf("got %q, want empty", out)
		}
	})

	t.Run("default rules load with bundled geo assets", func(t *testing.T) {
		geoDir, err := filepath.Abs("../assets/data")
		if err != nil {
			t.Fatal(err)
		}
		constant.SetHomeDir(geoDir)
		ruleLines := []string{
			"GEOIP,LAN,DIRECT,no-resolve",
			"GEOSITE,private,DIRECT",
			"GEOSITE,cn,DIRECT",
			"GEOIP,CN,DIRECT,no-resolve",
			"MATCH,PROXY",
		}
		for _, line := range ruleLines {
			parts := strings.Split(line, ",")
			tp := parts[0]
			payload := ""
			target := ""
			params := []string{}
			if tp == "MATCH" {
				target = parts[1]
			} else {
				payload = parts[1]
				target = parts[2]
				if len(parts) > 3 {
					params = parts[3:]
				}
			}
			if _, err := rules.ParseRule(tp, payload, target, params, nil); err != nil {
				t.Fatalf("rule %q failed to load: %v", line, err)
			}
		}
	})
}

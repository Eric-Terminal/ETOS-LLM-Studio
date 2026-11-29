package main

import (
	"archive/zip"
	"bytes"
	"encoding/base64"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestQuarantineExportKeepsSidecarsAndRejectsIncompleteZIP(t *testing.T) {
	const dir = "ChatSessions/DatabaseQuarantine"
	files := []struct{ name, data string }{
		{"old.sqlite", "SQLite format 3\x00"},
		{"old.sqlite-wal", "\x00\xff\x10"},
		{"old.sqlite-shm", ""},
	}
	for _, tc := range []struct {
		name string
		fail bool
	}{{"保留原始文件及空旁文件", false}, {"旁文件读取失败时返回错误", true}} {
		t.Run(tc.name, func(t *testing.T) {
			server := NewDebugServer("127.0.0.1", 7654)
			rec := httptest.NewRecorder()
			done := make(chan struct{})
			go func() {
				defer close(done)
				req := httptest.NewRequest(http.MethodPost, "/api/files/quarantine-export", strings.NewReader(`{"path":"`+dir+`"}`))
				server.handleAPIQuarantineExport(rec, req)
			}()
			reply := func(command, path string, response map[string]any) {
				t.Helper()
				for deadline := time.Now().Add(2 * time.Second); time.Now().Before(deadline); {
					if cmd, ok := server.dequeueCommand(); ok {
						if cmd["command"] != command || cmd["path"] != path {
							t.Fatalf("收到意外命令 %v", cmd)
						}
						response["request_id"] = cmd["request_id"]
						server.handleResponse(response)
						return
					}
					time.Sleep(time.Millisecond)
				}
				t.Fatalf("未收到 %s %s", command, path)
			}
			var items []map[string]any
			for _, file := range files {
				items = append(items, map[string]any{"name": file.name})
			}
			reply("list", dir, map[string]any{"status": "ok", "items": items})
			for _, file := range files {
				path := dir + "/" + file.name
				if tc.fail && strings.HasSuffix(path, "-wal") {
					reply("download", path, map[string]any{"status": "error", "message": "设备读取失败"})
					break
				}
				reply("download", path, map[string]any{"status": "ok", "path": path, "size": len(file.data),
					"data": base64.StdEncoding.EncodeToString([]byte(file.data))})
			}
			<-done
			if tc.fail {
				if rec.Code == http.StatusOK || !strings.Contains(rec.Body.String(), "old.sqlite-wal") {
					t.Fatalf("未报告旁文件失败：%d %s", rec.Code, rec.Body.String())
				}
				return
			}
			archive, err := zip.NewReader(bytes.NewReader(rec.Body.Bytes()), int64(rec.Body.Len()))
			if err != nil || rec.Code != http.StatusOK || len(archive.File) != len(files) {
				t.Fatalf("ZIP 响应异常：%d %v", rec.Code, err)
			}
			for _, file := range files {
				entry, err := archive.Open(file.name)
				if err != nil {
					t.Fatal(err)
				}
				data, err := io.ReadAll(entry)
				entry.Close()
				if err != nil || string(data) != file.data {
					t.Fatalf("%s 内容不符：%v", file.name, err)
				}
			}
		})
	}
}

package main

import (
	"archive/zip"
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path"
	"strings"
	"time"
)

const fileDownloadTimeout = 3 * time.Minute

// 隔离库可能无法由 SQLite 打开。只用设备已有的文件读取协议，保持库和旁文件的原始名称与字节。
func (s *DebugServer) writeQuarantineZIP(ctx context.Context, dst io.Writer, dir string) error {
	request := func(command, file string) (map[string]any, error) {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		response, err := s.sendCommandWithResponse(map[string]any{"command": command, "path": file}, fileDownloadTimeout)
		if err != nil {
			return nil, fmt.Errorf("%s：%w", file, err)
		}
		if asString(response["status"]) != "ok" {
			return nil, fmt.Errorf("%s：%s", file, asString(response["message"]))
		}
		return response, nil
	}
	list, err := request("list", dir)
	if err != nil {
		return err
	}
	archive := zip.NewWriter(dst)
	count := 0
	for _, item := range asMapSlice(list["items"]) {
		if fileItemIsDirectory(item) || asBool(item["isSymbolicLink"]) {
			continue
		}
		name := asString(item["name"])
		if !fs.ValidPath(name) || name == "." || strings.ContainsAny(name, "/\\:") {
			return fmt.Errorf("设备返回了无效文件名 %q", name)
		}
		file := path.Join(dir, name)
		response, err := request("download", file)
		if err != nil {
			return err
		}
		data, ok := response["data"].(string)
		if !ok || asString(response["path"]) != file || asBool(response["database_snapshot"]) {
			return fmt.Errorf("设备未返回 %s 的原始文件", file)
		}
		header := &zip.FileHeader{Name: name, Method: zip.Deflate}
		header.Modified = time.Unix(int64(asFloat64(item["modificationDate"])), 0).UTC()
		entry, err := archive.CreateHeader(header)
		if err != nil {
			return err
		}
		n, err := io.Copy(entry, base64.NewDecoder(base64.StdEncoding, strings.NewReader(data)))
		if err != nil {
			return fmt.Errorf("%s：%w", file, err)
		}
		if size, ok := response["size"]; ok && n != int64(asInt(size)) {
			return fmt.Errorf("%s 下载大小与设备不符", file)
		}
		count++
	}
	if count == 0 {
		return fmt.Errorf("%s 中没有可导出的文件", dir)
	}
	return archive.Close()
}

func (s *DebugServer) handleAPIQuarantineExport(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]any{"status": "error", "message": "仅支持 POST"})
		return
	}
	payload, err := decodeRequestMap(r)
	dir := asString(payload["path"])
	if err != nil || !fs.ValidPath(dir) || strings.ContainsAny(dir, "\\:") || path.Base(dir) != "DatabaseQuarantine" {
		writeJSON(w, http.StatusBadRequest, map[string]any{"status": "error", "message": "请选择 DatabaseQuarantine 目录"})
		return
	}
	// 先收齐整组文件再发送，避免断线时把缺少 WAL 的半份 ZIP 交给用户。
	file, err := os.CreateTemp("", "etos-quarantine-*.zip")
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"status": "error", "message": err.Error()})
		return
	}
	defer os.Remove(file.Name())
	defer file.Close()
	if err := s.writeQuarantineZIP(r.Context(), file, dir); err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]any{"status": "error", "message": err.Error()})
		return
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", `attachment; filename="DatabaseQuarantine.zip"`)
	w.Header().Set("Cache-Control", "no-store")
	http.ServeContent(w, r, "DatabaseQuarantine.zip", time.Time{}, file)
}

# 部署示例（`WEB-024`）

口径见 `docs/spec/DEPLOY-SPEC.md`。这里只有三份可直接拷用的文件，不含二进制、不含证书。

```
examples/deploy/
  nginx/tllweb.conf            TLS 终止 + 反代到 127.0.0.1:8080
  systemd/tllweb.service       Linux 服务单元（含 sandbox 加固）
  windows/tllweb-service.xml   Windows 服务定义（WinSW 包装，WinSW 自行下载）
```

## 最短路径（Linux）

1. 应用侧：`/opt/tllweb/` 放 `host/c/tllvm` 与 `build/app.tllbc`，
   `/etc/tllweb/tllweb.conf` 写 `bind = 127.0.0.1:8080`。
2. 反代：把 `nginx/tllweb.conf` 拷到 `/etc/nginx/conf.d/tllweb.conf`，
   把 `example.com` 与证书路径换成自己的，`nginx -t && systemctl reload nginx`。
3. 服务：按 `systemd/tllweb.service` 头部的命令建用户、目录、单元。
4. 验证：`curl -I http://<域名>/healthz` 应 301 到 https；
   `curl -sS https://<域名>/healthz` 应 200。

## 最短路径（Windows）

1. `C:\tllweb\` 放 `host\c\tllvm.exe` 与 `build\app.tllbc`。
2. 下载 WinSW，改名为 `tllweb-service.exe` 放到同目录，同目录放 `windows\tllweb-service.xml`。
3. 把 XML 里的 `REPLACE-WITH-64-HEX` 换成真实会话密钥，并收窄该文件 ACL。
4. `.\tllweb-service.exe install && .\tllweb-service.exe start`。
5. 反代仍建议用 nginx（Windows 版）跑同一份 `nginx/tllweb.conf`，把证书路径改成 Windows 路径。

## 三条不能忘的红线

1. **应用没有 TLS**：任何绕过反代的直连都是明文（DEPLOY-SPEC §2）。
2. **两个上限要对齐**：`client_max_body_size >= TLL_HTTP_MAX_BODY_BYTES`，
   `proxy_read_timeout > TLL_HTTP_READ_TIMEOUT_MS`，否则排错会排到应用头上。
3. **密钥不外泄**：`TLL_APP_SESSION_KEY` 只在 `tllweb.env`（0600）或 WinSW XML（ACL 收窄）里。

## 自检

- 静态（任何平台）：`pwsh -NoProfile -File scripts/verify-deploy.ps1`
- 真跑反代（Linux，需要 nginx/openssl/curl）：`bash scripts/verify-deploy.sh`

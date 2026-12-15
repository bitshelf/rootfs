## 变更说明

<!-- 请简述本 PR 的改动内容与动机 -->

## 提交前自检清单

- [ ] **命名与防泄漏**：未包含任何板卡厂商名、宿主机绝对路径、内网 IP、账号密码或二进制产物（`.deb` / `.img` / `.tar` / `.env`）。
- [ ] **本地门禁通过**：已运行 `./.tools/bin/just test`（静态检查、文档断链校验与单元测试全部通过）。
- [ ] **配置解析校验**：如改动 `mkosi.conf` / `mkosi.conf.d/` / `mkosi.profiles/`，已核对 `mkosi summary` 与 `--profile= --profile=ci-smoke summary`。
- [ ] **文档同步更新**：如有参数、配方或行为变更，已同步更新 `README.md` 与 `docs/` 下对应中文文档。

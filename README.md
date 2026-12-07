# imyai 腾讯云 AGS 自定义沙箱镜像（窗口 A）

本目录用于构建、离线验收并推送 **腾讯云 AGS（Agent Sandbox / Agent Runtime）** 自定义离线沙箱镜像，使 Agent 在**内网无公网隔离**模式下启动即具备完整的办公文档生成、图表绘制、PDF 渲染/转图自检、中文字体和 Node.js 校验能力，彻底消除沙箱内执行 `pip install` 导致的 `120s` 超时问题。

---

## 1. 目录结构与关键改进

| 文件 | 作用 |
|---|---|
| `Dockerfile` | 多阶段植入腾讯云 `envd:v0.5.14`、系统工具、LibreOffice/Poppler/Pandoc、中文字体、Node.js 20 LTS 与 Python 办公依赖 |
| `requirements.txt` | 预装 Python 数据分析、图表、Excel/Word/PPT/PDF 及解析工具清单 |
| `fonts/99-chinese-font-alias.conf` | 将 `Microsoft YaHei`、`微软雅黑`、`PingFang SC`、`SimHei`、`SimSun` 映射到预装的 `Noto Sans/Serif CJK SC`，防止中文变方块 |
| `config/matplotlibrc` | 全局配置 Matplotlib 使用 `Noto Sans CJK SC` 与 `axes.unicode_minus: False`，防止中文标题和负号乱码 |
| `scripts/verify-sandbox.py` | 镜像内全离线冒烟测试（检查 `envd`、权限、字体、全部依赖导入及 `.xlsx/.docx/.pdf/.pptx/.png/node` 端到端生成） |
| `scripts/build-and-push.sh` | Linux / 腾讯云 CVM 一键构建、`--network=none` 验收、`envd /health` 探测与推送脚本 |
| `scripts/build-and-push.ps1` | Windows PowerShell 版一键构建、验收与推送脚本 |
| `.dockerignore` / `.gitattributes` | 排除构建脚本与文档以减小镜像上下文；锁定 Linux 文件为 LF 换行符 |

### 相比初版方案的关键修正
1. **`envd` 必须以 `USER root` 启动**：E2B / 腾讯云 AGS 的 `envd` 守护进程以 `root` 运行，在接收 SDK 命令和文件操作时内部降权切换到 `user`（UID `1000`）。若在 `CMD ["/usr/bin/envd"]` 前设为 `USER user`，会触发 `setuid/setgid/setgroups: Operation not permitted`。本镜像已创建 `user`（`uid=1000`）、授权 `/home/user/workspace` 并建软链 `/workspace -> /home/user/workspace`，同时保持 `USER root` 运行 `envd`。
2. **国内镜像加速参数化**：默认使用腾讯云内网/国内源（`APT_MIRROR=mirrors.cloud.tencent.com`、`PIP_INDEX_URL=https://mirrors.cloud.tencent.com/pypi/simple`、`NODE_DIST_MIRROR=https://mirrors.cloud.tencent.com/nodejs-release`）；若在海外主机建镜像，传 `--overseas` 即可切回官方源。镜像运行时依然保持全离线能力。
3. **内置字体映射与离线自检**：与后端内置 Skill（`docx-generator` / `pdf-generator` / `spreadsheet-generator`）所要求的中文字体和工具链完全对齐。

---

## 2. 构建、离线自检与推送到 TCR

> 需在已安装 Docker（支持 `linux/amd64` / BuildKit）的本地机器或腾讯云 CVM 上执行。

### 2.1 登录腾讯云容器镜像服务（TCR）

以广州个人版为例（企业版请替换为企业版域名，如 `<实例名>.tencentcloudcr.com`）：

```bash
docker login ccr.ccs.tencentyun.com --username=<你的腾讯云UIN或TCR账号>
```

### 2.2 一键构建、验证并推送

**Linux / macOS / 腾讯云 CVM：**

```bash
cd imyai-sandbox-image
bash scripts/build-and-push.sh -n <你的命名空间> -t v1.0.0
```

**Windows PowerShell（需已安装 Docker Desktop）：**

```powershell
cd imyai-sandbox-image
.\scripts\build-and-push.ps1 -Namespace <你的命名空间> -Tag v1.0.0
```

常用可选参数：
- 仅本地构建与验证，暂不推送：追加 `--skip-push`（PowerShell 为 `-SkipPush`）
- 海外构建节点切官方源：追加 `--overseas`（PowerShell 为 `-Overseas`）
- 企业版 TCR 仓库：`-r <实例名>.tencentcloudcr.com`（PowerShell 为 `-Registry ...`）

脚本会自动依次执行：
1. `docker build --platform linux/amd64 ...`
2. `docker run --rm --network=none --entrypoint python3 ... /usr/local/bin/verify-sandbox.py`（断网验证所有工具与中文文档生成）
3. 后台启动镜像并探测 `http://127.0.0.1:<port>/health`，确认 `envd` `49983` 健康检查通过
4. `docker push` 推送到 TCR

---

## 3. 腾讯云 AGS 控制台「创建自定义沙箱」配置

进入 **腾讯云控制台 → Agent Runtime (AGS) → 沙箱工具 → 创建自定义沙箱**，按表逐项填写：

| 配置项 | 建议填写值 | 说明 |
|---|---|---|
| **工具名称** | `custom-imyai-office-v1` | 字母开头，仅含字母/数字/`-` |
| **生命周期** | **限时沙箱**，默认 `10分钟` | 与后端 `agentSandboxTimeoutMs`（默认 `600000`）对齐 |
| **资源类型** | CPU 资源 | — |
| **资源规格** | `2核` / 内存 `4Gi` / 系统盘默认 | 足够稳定运行 LibreOffice + WeasyPrint + Matplotlib |
| **健康检查** | 协议 `HTTP` / 端口 **`49983`** / 路径 **`/health`** | `envd` 监听 `49983`，确保实例顺利进入 `可用 / Running` |
| **启动命令（如页面提供）** | `/usr/bin/envd`（或留空使用镜像 `CMD`） | 若控制台显式要求填写命令，请填 `/usr/bin/envd` |
| **网络策略** | **沙箱内网** | 保持无公网隔离，禁止容器直连外网 |
| **存储配置** | 留空（不添加） | 工作区文件持久化由后端 COS / 本地存储服务接管 |
| **镜像** | `ccr.ccs.tencentyun.com/<你的命名空间>/imyai-sandbox` | 需与当前 AGS 地域同区或开启跨区拉取权限 |
| **镜像版本 (Tag)** | `v1.0.0` | 固定版本号；后续迭代升级 `v1.0.1` 便于灰度与回滚 |

创建完成后等待状态变为 **可用**，复制生成的模板 ID（格式如 `sdt-xxxxxxxx`）。

---

## 4. Admin 后台切换生效与回滚

1. 登录 **Admin 管理后台 → 工作流配置 → Tool Call 配置 → 云沙箱**。
2. 将 **云沙箱模板（Template）** 修改为新复制的 `sdt-xxxxxxxx`，点击保存（后端读取 `globalConfig` 表，保存后即时生效，无需重启服务）。
3. **回滚方案**：若新模板异常，在 Admin 后台将 **云沙箱模板（Template）** 改回原模板（默认 `code-interpreter-v1` 或上一稳定版本 `sdt-yyyyyyyy`）并保存即可秒级回滚。

---

## 5. 前端「工作」模式端到端验收清单

切换模板后，在前端「工作」模式依次发送以下 4 条测试指令，确认**全程无 `pip install` 耗时且产物正常渲染/可下载**：

1. **多 Sheet 带公式 Excel（`.xlsx`）**
   > 请在工作区生成一个 2026 年 Q1 销售汇总表 `output/q1-sales.xlsx`，包含「汇总」和「明细」两个 Sheet，使用真实的 `=SUM()` 和 `=AVERAGE()` 公式，中文表头冻结首行并自适应列宽。
2. **中文排版与插图 Word（`.docx`）**
   > 请生成一份项目周报 Word 文档 `output/weekly-report.docx`，使用微软雅黑中文字体、包含标题、要点列表、数据表格，并用 Matplotlib 生成一张中文柱状图插入文档中，最后转为 PNG 核对排版。
3. **离线中文 PDF（`.pdf`）**
   > 请用 WeasyPrint 或 ReportLab 生成一份带中文排版和分页页脚的 PDF 报告 `output/analysis.pdf`，并检查页数与文字渲染无乱码方块。
4. **多文件网页项目（HTML + CSS + JS）**
   > 请在 `output/dashboard/` 目录下生成一个多文件数据看板网页项目（包含 `index.html`、`styles.css` 和 `modules/charts.js`），并用 Node.js 检查 JS 语法正确性。

---

## 6. 常见问题排查

| 现象 | 排查方向 |
|---|---|
| 沙箱一直卡在启动中无法进入 `可用` | 检查健康检查是否配置为 `HTTP` + 端口 `49983` + 路径 `/health`；确认镜像为 `linux/amd64` 架构；检查控制台启动命令是否误覆盖为非 `envd` 进程。 |
| SDK 执行命令报 `Operation not permitted` / `Permission denied` | 确认 `Dockerfile` 中保持 `USER root` 运行 `/usr/bin/envd`，且 `/home/user/workspace` 属主为 `user:user`。 |
| PDF/Word 转图片后中文显示方块 | 检查镜像内 `fc-list :lang=zh` 与 `fc-match "Microsoft YaHei"` 输出，确认 `fonts/99-chinese-font-alias.conf` 已拷贝至 `/etc/fonts/conf.d/` 并执行 `fc-cache -fv`。 |
| 拉取 TCR 镜像失败 | 确认镜像地址与 Tag 拼写正确、AGS 与 TCR 处于同一地域（或已配置访问凭证/公开权限）。 |

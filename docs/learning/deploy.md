# Render 部署

把本機容器變成公開網址的三件事：平台照 `Dockerfile` 建出映像、啟動時注入環境變數、對外暴露一個網址並定期確認服務還活著。本檔只講這三件事的機制；操作步驟與驗證指令見 [README 的 Deploy 段](../README.md#deploy)。

## 解決什麼問題

`dotnet run` 只能在本機跑。公開 demo 需要一台長期開著的電腦：有人負責建置、有人負責啟動、有人負責給網址。Render 把這三件事包在一起：連上 GitHub repo，`main` 一推送就自動重建並重新部署。

## 三個機制

**建置（Build）**：Render 照 repo 的 `Dockerfile` 建映像，與本機 `docker build` 同一份輸入、同一份輸出。差別只有觸發方式：本機是手動下指令，平台是 `main` 推送自動觸發。

**環境變數注入（Environment）**：映像裡沒有任何機密。啟動時平台把五個變數（`PORT`、`ADMIN_PASSWORD`、`JWT_SECRET`、`ConnectionStrings__DefaultConnection`、`CORS_ORIGIN`）灌進容器，程式以 `Environment.GetEnvironmentVariable` 讀到（與本機 `--env-file` 同一個位置進來）。這就是為什麼 Dockerfile 與 `.dockerignore` 必須排除 `.env*`：寫進圖層的機密等於公開。

**公開網址與健康檢查（Networking）**：平台配一個 `*.onrender.com` 網址，把外部連線轉給容器內的埠。容器內聽哪個埠由 `PORT` 決定（`Program.cs` 以 `UseUrls` 綁 `http://0.0.0.0:{PORT}`），Render 注入自己的值，映像內的 8080 只是直接執行時的預設。健康檢查是平台每隔幾秒打一次的探測：對剛部署的新實例，要等所有新實例同時通過才轉流量（15 分鐘內未通過就取消該次部署、舊版繼續服務）；對執行中的實例，連續失敗 15 秒停止轉流量、60 秒自動重啟。HTTP 檢查的通過條件是 5 秒內回 2xx／3xx，本專案已在 Render 設定路徑為 `/health`。

## 本專案的 Render 設定對照

| 項目 | 值 | 備註 |
| --- | --- | --- |
| Service Type | Web Service | 長期執行的 HTTP 服務 |
| Environment | Docker | 吃 repo 根目錄（`Web3D.Backend/`）的 `Dockerfile` |
| Health Check Path | `/health`（已設定） | 5 秒內回 200 才算通過；刻意不查資料庫，理由見常見坑 |
| `PORT` | 平台注入 | 覆寫映像內的 8080 |
| `ConnectionStrings__DefaultConnection` | 平台注入 | 雙底線表示巢狀 key；與 Node 版共用同一顆資料庫 |
| `CORS_ORIGIN` | 平台注入 | 只放 demo 來源 `https://maxyeh666.github.io` |
| `ADMIN_PASSWORD`、`JWT_SECRET` | 平台注入 | 未設則啟動失敗（與本機行為一致） |

## 免費方案的休眠

Render 免費方案閒置 15 分鐘（官方文件原文：goes 15 minutes without receiving any inbound traffic）會把服務暫停（休眠），下一個請求進來才喚醒；官方說明喚醒「約一分鐘」（takes about one minute）。喚醒期間請求會等，不是失敗。前端為此設了三層：65 秒逾時、`GET` 自動重試、超過 5 秒顯示慢速提示；65 秒是對官方聲明的最壞情況留餘裕，不是對實測最佳值推。平台健康檢查不會讓服務保持清醒：本次每輪量測都等滿 15 分鐘即進入休眠（喚醒 14.6–22.4 秒即為證據），健康檢查只針對已啟動的實例。休眠只影響首次請求的等待時間，不影響部署本身。

### 喚醒的三段時間（2026-11-28 實測）

冷啟動不是一個數字，而是三段相加，量哪條端點會得到不同的數字：

| 段 | C# 版 | Node 版 | 說明 |
| --- | --- | --- | --- |
| 平台喚醒 | 14.6–22.4 秒 | 同範圍 | 以不碰資料庫的 `/health` 量到；與語言、部署方式無關，是三段裡變異最大的一段 |
| 首次資料查詢 | 約 7.4 秒 | 約 0.3 秒 | 行程內的首次請求暖機（C# 為即時編譯＋EF Core 首次查詢編譯；資料庫已被另一版喚醒時 C# 仍要 7.3 秒，故非資料庫喚醒） |
| 訪客首屏（`/assets` 冷啟首請求） | 21.5／24.3 秒 | 17.9／18.7 秒 | 兩服務各兩輪、每輪都等滿 15 分鐘閒置；11-01 的 50–52 秒（Node 單次量測）今日未複現 |

量測方法（公平比較的必要步驟）：等服務閒置滿 15 分鐘且期間不打任何請求，先單發 `/health`（得平台喚醒），再單發 `/assets`（得首次查詢暖機）；要量訪客實際體驗，則在另一輪閒置後直接首發 `/assets`。兩輪交替先後順序並記錄，可避免共用資料庫的喚醒被重複計算。

## 常見坑

- **建置不需要資料庫**：C# 版的 `Dockerfile` 建置期只做 `restore` 與 `publish`，不連資料庫；連線只在啟動後第一次請求時建立。Node 版曾因 build 階段跑 migration 連不上休眠中的資料庫而失敗，C# 版沒有這個問題（代價是資料表必須已存在，由 Node 版的 migration 建立）。
- **連線字串的 key 名**：ASP.NET Core 以雙底線表示巢狀，`ConnectionStrings__DefaultConnection` 對應程式讀的 `ConnectionStrings:DefaultConnection`；寫成單底線或點，程式讀不到而非報錯，要以「啟動失敗」反推。
- **`CORS_ORIGIN` 沒含呼叫端來源**：瀏覽器 preflight 回 204 但不帶 `allow-origin`，症狀是 demo 站讀不到資料、直接打 API 卻正常；在 Render 改變數後需重新部署才生效。
- **映像更新靠推送**：改程式只改 repo 不會自動上線，要推送到 `main` 觸發重建；前端切換後端則是前端 repo 的手動 workflow（見前端 README）。
- **`/health` 刻意不查資料庫**：Render 官方建議健康檢查做「關鍵檢查」（例如查一次資料庫確認連通），本專案不這麼做。理由是 HTTP 檢查要求 5 秒內回 2xx，而資料庫喚醒可長達數秒、暫時失敗會讓檢查連續失敗並觸發重啟；代價是資料庫故障不會被平台偵測，只能靠 `/health/db` 與部署後手動驗證。
- **Docker 的 `HEALTHCHECK` 與平台健康檢查不是同一件事**：前者寫在 Dockerfile，由容器執行環境定期跑指令自我檢查（本專案未設；Dockerfile 層級的自我檢查目前沒有，存活判斷交由平台健康檢查）；後者是平台從外部打的 HTTP／TCP 探測，設定在 Render 上（已設為 `/health`）。

## 與其他文件的分工

- 容器本身的機制（映像、圖層、兩階段建置、埠映射）見 [Docker 容器化](./docker.md)。
- 操作步驟與每次部署後要跑的驗證見 [README 的 Deploy 段](../README.md#deploy)。
- 當天的決策理由見 [CHANGELOG 的 2026-11-28 則](../CHANGELOG.md)。

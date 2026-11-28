# Web 3D Viewer Backend（C#）

3D Viewer 的後端，以 ASP.NET Core 實作。
API 規格沿用 Node.js 版（[web3D_proto_backend](https://github.com/maxyeh666/web3D_proto_backend)）：
端點、錯誤碼、資料形狀都一致，前端切換後端時不需改程式。

## Goal

建立獨立 Backend，讓 3D Viewer 的 Asset 從 Frontend Config 演進為可透過 API 管理的資料。

```text
React / R3F
     ↓
REST API
     ↓
ASP.NET Core
     ↓
PostgreSQL
```

## Tech Stack

- .NET 10（ASP.NET Core）
- EF Core + Npgsql（PostgreSQL 的 .NET 驅動）
- PostgreSQL
- JWT（HS256）
- OpenAPI（開發環境掛載 `/openapi/v1.json`，正式環境不掛）
- Docker（兩階段建置；最終映像不含 SDK，約 370 MB；Render 以本映像部署）

資料表結構由手寫 SQL migration 管理，EF Core 負責資料讀寫。
Migration 與 Node.js 版共用同一批 SQL，目前由 Node.js 版執行（C# 版不跑 migration）。

## Progress Log

開發過程與設計決策見 [CHANGELOG.md](./CHANGELOG.md)。

## Roadmap

### Phase 1 — 環境與骨架

- [x] 建立分層資料夾（Controllers、Services、Data、Models、Constants、Middleware）與專案基本設定
- [x] 開發埠改為 `3000`，與前端 `VITE_API_BASE_URL` 一致
- [x] CORS（`CORS_ORIGIN` 白名單；未設定不限來源；方法與標頭全開，與 Node 版對齊；掛在 `UseHttpsRedirection` 之前）
- [x] API 存取日誌（`ApiRequestLoggingMiddleware`：`[API] 方法 路徑 狀態碼 耗時ms`，掛管線最外層）
- [x] 統一錯誤回應的全域設定（見 Phase 3，已完成）
- [x] `GET /health`、`GET /health/db`

### Phase 2 — Database

- [x] Npgsql 連線 PostgreSQL，建立 `assets` 資料表對應的實體
- [x] 資料表與預設資料已存在（由 Node.js 版套用 `000`–`004` 建立；C# 版不執行 migration，只讀寫資料）
- [x] `updatedAt` 輸出格式與 Node.js 版一致（`AssetService.ToDetailDto` 以 `yyyy-MM-ddTHH:mm:ss.fff'Z'` 輸出）

### Phase 3 — 錯誤處理與驗證

- [x] 錯誤碼與 HTTP 狀態碼對照表（與 Node.js 版一致，見 `Constants/ApiErrors.cs`）
- [x] 例外與 404 的統一處理（`ExceptionMiddleware` 掛最前、`MapFallback("{*path}")` 放最後，皆回契約形狀）
- [x] 請求資料驗證（資產 id、請求內容、登入密碼；驗證失敗回 400 `INVALID_REQUEST_BODY`，錯誤本文已統一）

### Phase 4 — API

- [x] `GET /assets`

- [x] `GET /assets/{id}`
- [x] `PUT /assets/{id}`（需管理者 token）
- [x] `POST /auth/login`
- [x] `GET /models/{modelKey}`（白名單查表，回 glb）

### Phase 5 — 整合與上線

- [x] 用 `.http` 對 C# 與 Node.js 兩版各驗一輪，確認狀態碼與回應欄位一致（C# 版線上服務已逐支驗過；兩版共用同一顆資料庫，回應形狀一致，見 [CHANGELOG.md](./CHANGELOG.md) 的 2026-11-28 則）
- [x] 前端以 `VITE_API_BASE_URL` 指向本服務，實測載入與儲存資產（GitHub Pages 以手動 workflow 選 `csharp` 部署，線上 demo 直接打本服務；`/assets`、`/assets/2`、模型檔、`PUT` 儲存皆已驗過）
- [x] 部署到雲端（RENDER、正式環境變數）—— `https://web3d-backend.onrender.com`（Docker 映像部署，見 [Deploy](#deploy) 段）

## API

| Method | Path | 說明 | 狀態碼 |
| --- | --- | --- | --- |
| GET | `/health` | 服務狀態 | 200 |
| GET | `/health/db` | 資料庫連線狀態（含 `durationMs`） | 200（`{"status","database":{"connected"},"durationMs"}`），連線失敗 500 `INTERNAL_SERVER_ERROR` |
| GET | `/assets` | 取得全部資產（摘要，只含辨識欄位） | 200 |
| GET | `/assets/{id}` | 取得單一資產 | 200；id 格式不合法 400 `INVALID_ASSET_ID`、不存在 404 `ASSET_NOT_FOUND` |
| PUT | `/assets/{id}` | 更新單一資產（需管理者 token） | 200；無 token／簽章不符／過期 401 `UNAUTHORIZED`、非 admin 角色 403 `FORBIDDEN`、內容不合法 400 `INVALID_REQUEST_BODY`；id 格式不合法 400 `INVALID_ASSET_ID`、不存在 404 `ASSET_NOT_FOUND` |
| POST | `/auth/login` | 管理者登入，回傳 15 分鐘有效的 JWT | 200；密碼錯誤 401 `INVALID_CREDENTIALS` |
| GET | `/models/{modelKey}` | 取得模型檔（白名單查表；未登記的 key 回 404 `MODEL_NOT_FOUND`） | 200；未登記 404 `MODEL_NOT_FOUND` |

錯誤回應統一為 `{ "error": { "code", "message" } }`，錯誤碼與狀態碼對照同 Node.js 版
（400 `INVALID_ASSET_ID` / `INVALID_REQUEST_BODY`、401 `INVALID_CREDENTIALS` / `UNAUTHORIZED`、
403 `FORBIDDEN`、404 `ASSET_NOT_FOUND` / `MODEL_NOT_FOUND` / `ROUTE_NOT_FOUND`、500 `INTERNAL_SERVER_ERROR`）。
例外、未知路由、驗證失敗、Controller 明確回錯與 `/health/db` 連線失敗都回同一形狀（含 500 `INTERNAL_SERVER_ERROR`）。

開發環境（`dotnet run`）另提供 OpenAPI 文件：`GET http://localhost:3000/openapi/v1.json`（正式環境不掛載）；匯出的快照見 [`docs/openapi.json`](./docs/openapi.json)，需管理者 token 的端點（目前只有 `PUT /assets/{id}`）已在文件中以 `security` 標示。

## Model

模型檔放後端根目錄的 `ModelFiles/`（`MaterialsVariantsShoe.glb` 與授權標註；部署時由建置設定複製到輸出目錄）。
`GET /models/{modelKey}` 只認白名單內的 key，回 `Content-Type: model/gltf-binary`，可快取一小時並支援分段下載；未登記的 key 回 404 `MODEL_NOT_FOUND`。

## 認證

- `POST /auth/login`：請求本文 `{ "password": "..." }`。密碼正確回 `{ "token": "..." }`；密碼錯誤回 401 `INVALID_CREDENTIALS`。
- token 用 HS256 簽發，有效 15 分鐘，claims 只有 `role: admin`。
- 需要 token 的端點：`PUT /assets/{id}`。用法：標頭 `Authorization: Bearer <token>`。未帶 token、token 過期或簽章不符皆回 401 `UNAUTHORIZED`；角色不符回 403 `FORBIDDEN`。

## Asset

資料形狀與 Node.js 版相同：

```text
Asset
├── id          ← 字串（對應資料庫 BIGINT）
├── name
├── config      ← 整包場景設定（JSONB）
├── updatedAt   ← ISO 8601 字串
└── modelKey    ← 模型檔的 key（資料庫存 key，不存絕對 URL）
```

`config` 的內容會隨資產類型變化，整包存成一欄，不拆成個別欄位。

## Project Structure

```text
Web3D.Backend/
├── Constants/      ApiErrors.cs           錯誤碼常數（與 Node 版一致）
├── Controllers/    AssetController.cs     GET /assets、GET/PUT /assets/{id}（PUT 需管理者 token）
│                   AuthController.cs      POST /auth/login（簽發 JWT）
│                   HealthController.cs    GET /health、GET /health/db
│                   ModelController.cs     GET /models/{modelKey}（白名單查表，回 glb）
├── Services/       AssetService.cs        資產查詢與更新
│                   AuthService.cs         密碼比對與 token 簽發
├── Data/           AppDbContext.cs        資料庫對應與 DbSet
├── Middleware/     ExceptionMiddleware.cs 未處理例外 → 500，掛管線最前
├── Models/         Asset.cs               Entity，對應 assets 資料表
│                   AssetSummaryDto.cs     清單回應（id / name）
│                   AssetDetailDto.cs      單筆回應（config / updatedAt / modelKey）
│                   UpdateAssetDto.cs      PUT 請求本文（逐層驗證；缺 model 補預設）
│                   LoginDto.cs            登入請求本文（password）
│                   ApiErrorResponse.cs    錯誤回應外層（{"error":{"code","message"}}）
├── HttpFiles/     Requests.http          手動呼叫樣板（7 支端點；先送登入取 token）
├── OpenApi/       BearerSecurityTransformers.cs （document 與 operation 轉換器）
├── ModelFiles/                       模型檔（MaterialsVariantsShoe.glb）與授權標註
├── Program.cs                         DI 註冊與 middleware 設定
├── appsettings.json                   非機密設定（連線字串留空，由 user-secrets 補）
├── Properties/launchSettings.json     本機啟動參數（埠 3000）
├── Dockerfile                         兩階段建置（SDK 編譯 → runtime 執行）
├── .dockerignore                      建置時排除的檔案（bin、obj、.env*）
├── docs/openapi.json                 開發環境匯出的 API 規格快照（OpenAPI 3.1.1）
└── docs/learning/                    筆記：architecture（架構總覽）
                                        ＋csharp-basics（C# 與 TS 對照）
                                        ＋ef-core（查詢翻譯與型別對應）
                                        ＋aspnet-core（啟動、請求管線、驗證、DI、分層）
                                        ＋auth（JWT、claim、簽發型別鏈）
                                        ＋dotnet-packages（怎麼找、要不要裝套件）
                                        ＋error-handling（四個錯誤出口、與 Node 版對照）
                                        ＋static-files（模型檔託管、回應標頭）
                                        ＋dotnet-project（csproj 與建置）
                                        ＋docker（容器化、指令、常見坑）
                                        ＋deploy（Render 部署流程、休眠）
```

## 共用且不可變動的部分
C# 版與 Node.js 版是同一套系統的兩個實作，以下項目共用、不因換語言而改變：

- **API 契約**：端點、請求／回應形狀、錯誤碼與狀態碼
- **資料庫結構**：`assets` 資料表、`schema_migrations` 記錄表
- **Migration 內容**：沿用 Node.js 版的 SQL 檔（`000`–`004`），不新增、不修改

兩版可以接同一顆資料庫：migration 以檔名記錄在 `schema_migrations`，已套用過的會跳過。
要改動上面任一項，必須兩個版本一起改、一起上線，否則前端會遇到行為不一致。

## C# 版與 Node.js 版的差異（實作方式）

只換實作方式，不動上面的契約與資料庫結構：

- **資料存取**：EF Core（Node 版用 `pg` 直接寫 SQL）。資料表結構仍由手寫 SQL migration 管理，
  不啟用 EF Migrations，避免兩套版本工具互相覆蓋。
- **設定來源**：`dotnet user-secrets`，不讀取 `.env`；部署仍由平台環境變數提供。
- **埠**：沿用 `3000`，與前端 `VITE_API_BASE_URL` 的預設值一致（與 Node.js 版同埠，兩版不可同時啟動；要對照驗證時先後啟動即可；部署平台以 `PORT` 環境變數覆寫）。
- **認證**：驗請求的 token 用 `JwtBearer`，簽登入 token 用 `System.IdentityModel.Tokens.Jwt`（HS256、claim 名 `role` 與 Node 版一致）。

## Docker

容器化讓執行環境隨程式碼一同進版控：映像以兩階段建置（`dotnet/sdk:10.0` 編譯、`dotnet/aspnet:10.0` 執行），最終映像約 370 MB，不含編譯器與原始碼。工作目錄一律是 `Web3D.Backend/`（build context 與 `.env.docker` 都在這）。

```bash
# 1. 建置映像（不帶 -f，預設找 context 根目錄的 Dockerfile）
docker build -t web3d-backend .

# 2. 準備環境變數檔（不進版控，.gitignore 的 .env.* 已排除）
#    需要的變數：PORT、ADMIN_PASSWORD、JWT_SECRET、ConnectionStrings__DefaultConnection、CORS_ORIGIN
#    連到宿主機的資料庫時 Host 用 host.docker.internal（容器內的 localhost 是容器自己；
#    Linux 主機需另外加 --add-host=host.docker.internal:host-gateway）

# 3. 啟動容器（對外 3000 對應容器內 8080）
docker run -d --name web3d-backend -p 3000:8080 --env-file .env.docker web3d-backend

# 4. 驗證
curl.exe http://localhost:3000/health     # {"status":"ok"}
docker logs --tail 20 web3d-backend        # Hosting environment: Production

# 5. 停止與清除（--name 不能重複，舊容器要先刪）
docker stop web3d-backend; docker rm web3d-backend
```

映像內固定 `ASPNETCORE_ENVIRONMENT=Production`（正式映像不提供 `/openapi`），機密一律由 `--env-file` 或部署平台的環境變數注入，不寫進映像。
部署平台的 `PORT` 會覆寫映像內的 8080，應用程式本來就以 `PORT` 決定監聽埠。
詳細的名詞對照、逐段說明與指令解說見 [docs/learning/docker.md](./docs/learning/docker.md)。

## Development

```bash
dotnet restore

# 連線字串：本機存在 user-secrets，不進版控
dotnet user-secrets set "ConnectionStrings:DefaultConnection" "Host=localhost;Port=5432;Database=web3d_proto;Username=<帳號>;Password=<密碼>"
dotnet user-secrets list   # 確認 key 名稱是 ConnectionStrings:DefaultConnection
dotnet user-secrets set "JWT_SECRET" "<簽發與驗證 token 共用的隨機長字串>"
dotnet user-secrets set "ADMIN_PASSWORD" "<管理員登入密碼>"
# JWT_SECRET、ADMIN_PASSWORD 沒設，啟動就丟例外（以上皆在開始監聽前）。

# 資料表需先存在：由 Node.js 版套用 migration（000–004）建立，C# 版不執行 migration.
# 資料表不存在時，GET /assets 會回 42P01 relation "assets" does not exist.
# 驗證（另開一個終端機）：curl.exe http://localhost:3000/assets，預期回 [{"id":"1","name":"..."}]
dotnet run                # http://localhost:3000
```

連線字串只在 user-secrets（本機）或 `ConnectionStrings__DefaultConnection`（部署環境變數；
ASP.NET Core 以雙底線表示巢狀 key）提供，名字與 Node.js 版的 `DATABASE_URL` 不同，
這是實作差異、不是契約差異。
其餘名稱維持與 Node.js 版相同：`ADMIN_PASSWORD`、`JWT_SECRET`、`CORS_ORIGIN`、`PORT`。
`CORS_ORIGIN` 沒設不限來源，有設則以逗號分隔白名單；`PORT` 沒設用框架預設值（本機為 3000）。
啟動檢查：`JWT_SECRET`、`ADMIN_PASSWORD` 沒設就啟動失敗；`PORT` 值非法、
`CORS_ORIGIN` 有設卻拆不出任何來源，也啟動失敗——以上皆在開始監聽前。
連線設定（寫死在程式碼、不要求各環境連線字串自帶，本機與 Render 相同）：
建立連線逾時 15 秒（Neon 喚醒用）、單一 SQL 5 秒、程序連線池上限 5、閒置 30 秒起回收。

也可以改用容器執行，指令與環境變數見 [Docker](#docker) 段。

## Deploy

線上服務：`https://web3d-backend.onrender.com`。Render 以本 repo 的 `Dockerfile` 建置 Docker 映像並部署，
環境變數僅由 Render 平台注入，不進映像。

### 環境變數

| 變數 | 用途 | 說明 |
| --- | --- | --- |
| `PORT` | 監聽埠 | 由 Render 注入覆寫映像內的 8080（`Program.cs` 以它決定監聽位址） |
| `ADMIN_PASSWORD` | 管理者登入密碼 | 未設定時啟動失敗 |
| `JWT_SECRET` | token 簽發與驗證共用的隨機長字串 | 未設定時啟動失敗 |
| `ConnectionStrings__DefaultConnection` | PostgreSQL 連線字串（雙底線表示巢狀 key） | 與 Node 版共用同一顆資料庫 |
| `CORS_ORIGIN` | 前端來源白名單（逗號分隔） | 未設定不限來源；部署正式站只放 demo 來源，有設卻拆不出來源即啟動失敗 |

### 更新流程

`main` 推送 → Render 自動重建並重新部署。新版本要通過平台的健康檢查（Health Check Path = `/health`，5 秒內回 200）才會開始收流量；未通過則該次部署取消、舊版繼續服務。前端 Pages 切換後端是另一個 repo 的操作，
見前端 README 的「切換遠端後端（GitHub Pages）」段。

### 免費方案的休眠

Render 免費方案閒置 15 分鐘（無任何 inbound 流量）後休眠，下一個請求進來才喚醒。2026-11-28 實測（單一請求計時，兩服務各兩輪、每輪都等到 15 分鐘門檻之後）：

- 平台喚醒：14.6–22.4 秒（以不碰資料庫的 `/health` 量到；與語言無關，是三段裡變異最大的一段）
- 冷啟後第一筆資料查詢：C# 約 7.4 秒（行程內的首次請求暖機，即時編譯＋EF Core 首次查詢編譯；資料庫已被另一版喚醒時仍要 7.3 秒，屬行程自身而非資料庫喚醒）。同時段 Node 版約 0.3 秒
- 訪客首屏（`GET /assets` 冷啟首請求）：21.5 與 24.3 秒

前端的 65 秒逾時、`GET` 自動重試、5 秒慢速提示就是為這段等待設計（Render 官方說明喚醒「約一分鐘」，65 秒是以平台聲明的最壞情況留餘裕，不是以實測最佳值推）。休眠不影響部署本身。

### 部署後驗證

```bash
# 1. 服務存活
curl.exe https://web3d-backend.onrender.com/health
# 預期 {"status":"ok"}（休眠喚醒時可能等約一分鐘）

# 2. 資料庫連通
curl.exe https://web3d-backend.onrender.com/health/db
# 預期 {"status":"ok","database":{"connected":true},"durationMs":<毫秒>}

# 3. 資產列表
curl.exe https://web3d-backend.onrender.com/assets
# 預期 [{"id":"1","name":"Default Cube"},{"id":"2","name":"Materials Variants Shoe"}]

# 4. 模型檔（只取第 1 個位元組驗 Range）
curl.exe -s -D - -r 0-0 -o NUL https://web3d-backend.onrender.com/models/materials-variants-shoe
# 預期 206、content-range: bytes 0-0/7833592、model/gltf-binary、cache-control: public, max-age=3600

# 5. 錯誤契約（未帶 token 的 Save）
curl.exe -s -X PUT -H "Content-Type: application/json" -d "{}" https://web3d-backend.onrender.com/assets/2
# 預期 401 {"error":{"code":"UNAUTHORIZED","message":"Authorization required"}}

# 6. 寫入驗證（需管理者密碼；在 demo 站或管理頁實際改色後 Save，重新載入仍保留）
```

## Non-goals

- `POST` / `DELETE /assets`：App 本身不新增、也不刪除資產
- `PATCH /assets/{id}`
- 自動化測試
- 物件儲存與 CDN

## Related Project

- 前端：[`web3D_proto_react`](https://github.com/maxyeh666/web3D_proto_react)（線上 demo：https://maxyeh666.github.io/web3D_proto_react/，目前指向本服務）
- Node.js 版後端：[`web3D_proto_backend`](https://github.com/maxyeh666/web3D_proto_backend)（與本服務共用同一顆資料庫，仍在線上）

線上服務：`https://web3d-backend.onrender.com`，部署方式與驗證見 [Deploy](#deploy) 段。

前端以 `VITE_API_BASE_URL` 指定後端位址（預設 `http://localhost:3000`）。
未設定時，前端改用本機資料來源，不發出任何網路請求。

# Docker：從 Dockerfile 到可執行的容器

收「這個後端怎麼被包成一個可執行的容器」：先說明 Docker 解決什麼問題，再建立映像、容器、圖層的心智模型；接著讀一次 `docker build` 的輸出、逐段讀本專案的 Dockerfile；之後解釋兩階段建置與快取、build context、埠路徑圖、環境變數（含範本與優先序）；最後給一輪完整操作流程、排查方法、指令字典、常見坑與 `compose` 定位。
與 [dotnet-project.md](./dotnet-project.md)（.NET 專案設定：csproj 與建置）的分工：那一篇講宿主機上的 `dotnet build`／`dotnet publish` 與目錄對照；本篇講那些步驟移入容器後，多出哪幾層（映像、圖層、埠映射）。複製規則（`ModelFiles/` 如何跟著 publish）見 [模型檔託管](./static-files.md)。

## Docker 解決什麼問題

同一個後端要在三個地方執行，環境都不一樣：

- 同事的電腦可能沒裝 .NET 10 SDK，`dotnet run` 第一步就失敗。
- 部署平台（例如 Render）是 Linux，本機是 Windows，編譯產物不能直接搬過去。
- 本機 `dotnet run` 走 `launchSettings.json`（Development），正式環境走環境變數注入（Production），兩邊的啟動方式不同。

Docker 的做法是把「執行環境」（.NET runtime、系統函式庫）與「程式」（publish 輸出）包成同一個交付物：映像（image）。拿到映像的人不需要裝 SDK，只要啟動容器（container）就能得到相同的執行結果。後面先建立心智模型、讀一次建置輸出，再逐段讀 Dockerfile 的每一行。

## 心智模型：三個名詞，一次一個

先只記三個，按順序出現：

1. **Dockerfile**：建置說明書（純文字檔）。內容是一條條指令，Docker 依序執行，每條指令產生一層。
2. **映像（image）**：成品。唯讀的模板，是 `docker build` 的輸出。映像本身不執行，僅記錄「執行環境與程式備妥後的狀態」。可以把映像想成安裝完成的機器快照：同一份快照可以啟動很多次，每次啟動互不干擾。
3. **容器（container）**：執行中實例。由 `docker run` 從映像啟動，是實際在執行的程序。

用本專案驗證這個模型：同一個映像啟動兩次，`docker ps` 會看到兩行：`CONTAINER ID` 不同（兩個執行實例），`IMAGE` 欄都是 `web3d-backend:latest`（同一份模板）。刪除容器不會影響映像；但容器內寫入的暫存變更會隨容器刪除而消失，因為容器層本身不在映像內。

```powershell
# 需先備好 .env.docker（見環境變數一節）
docker run -d --name demo-a -p 3000:8080 --env-file .env.docker web3d-backend
docker run -d --name demo-b -p 3001:8080 --env-file .env.docker web3d-backend
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}'
docker stop demo-a demo-b; docker rm demo-a demo-b
```

`--format` 只是在輸出中挑欄位顯示，不影響容器本身；上面四行執行完即清除，不留殘留。

第四個名詞**圖層（layer）**等讀到建置輸出時再展開：每一條 Dockerfile 指令產生一層，層層堆疊成映像。現在只需要知道一條性質：圖層建好就不可修改。所以機密一旦被 `COPY` 進某一層，之後在下一層刪除也無效（內容仍留在下層，取得該映像者可還原）。

Node 對照：宿主機上 `npm ci && npm run build` 的 `dist/` 是「成品」，`node dist/index.js` 為「執行中」。Docker 多做的是把 Node 執行檔與系統相依也一起裝進映像，執行環境不再依賴宿主機已安裝的內容。

## 前置檢查：Docker 有沒有在跑

開始之前先確認 Docker Desktop 已啟動（Windows 需手動開，工作列出現鯨魚圖示）：

```powershell
docker version
docker info
```

`docker version` 會印出 Client（命令列工具）與 Server（背景執行的 Docker 引擎，本機實測 `Client=29.9.3 Server=29.9.3`）兩段版本，兩段都要出現才算正常。Server 缺失時會看到 `error during connect` 之類的錯誤，原因是 Docker Desktop 沒開，啟動它即可。`docker info` 顯示容器與映像的數量、儲存與網路狀態；之後出問題要請人幫忙時，把這份輸出貼過去。

## `docker build` 的輸出怎麼讀

建置由兩部分組成：先把 build context 的全部內容送進建置程序，再依序執行 Dockerfile 的每一行，輸出會標出目前在第幾層：

- `FROM` 的那層會先下載基底映像。本專案第一階段用 `sdk:10.0`（含完整工具鏈，下載量以 GB 計，請耐心等待）；只有第一次需要下載，之後就用本機已有的。
- 每一層以 `=> [build 1/7]` 這類編號標示（`1/7` 表示共 7 層的第 1 層）。若該層的指令與輸入都沒變，會標 `CACHED` 表示直接沿用上次的結果，這就是「兩階段與建置快取」一節的機制實際運作的樣子。
- 建置結束時出現 `naming to docker.io/library/web3d-backend:latest` 即成功（前面 `docker.io/library/` 是 Docker Hub 上官方命名空間的預設前綴，可忽略）。

失敗時看第一個沒有 `CACHED`、以 `ERROR` 結尾的 `=> [...]` 步驟，那就是正在執行的 Dockerfile 指令（排查方法見「出錯時怎麼查」）。

這裡可以驗證「圖層」的定義：跑完建置後執行 `docker history web3d-backend`，會看到映像由哪些層疊成、每層多大。`COPY --from=build` 那層即發佈輸出的大小；下次修改 Dockerfile 重建時，未變動的層顯示沿用。
## 本專案 Dockerfile 逐段解說

本專案的 Dockerfile 有兩個 `FROM`，代表兩次建置階段：第一階段用 `sdk:10.0`（含編譯器與工具鏈）負責編譯，第二階段用 `aspnet:10.0`（只有執行需要的元件）負責承載執行結果。`AS build` 與 `AS final` 是替階段取名，第二階段用 `COPY --from=build` 按名稱取用第一階段的檔案。`FROM` 換行即換基底映像：第二階段的內容與第一階段無關，最終映像只含第二階段累積的層。

- `FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build`：第一階段的起點。`sdk` 映像含編譯器、MSBuild（.NET 的建置引擎）、NuGet 工具鏈。`AS build` 只是替這個階段取名，之後 `COPY --from=build` 用該名稱取用該階段的檔案。
- `WORKDIR /src`：之後的指令都在 `/src` 下執行（`WORKDIR` 會自動建目錄，相當於固定在該目錄的 `cd`）。
- `COPY ["Web3D.Backend.csproj", "./"]`：專案檔先複製。只複製 `csproj`（套件需求清單），目的見下一節建置快取。
- `RUN dotnet restore "Web3D.Backend.csproj"`：下載依賴（對照 `npm install`）。
- `COPY . .`：把 build context（送進建置程序的目錄範圍，見「build context」節）的內容複製到 `/src`。
- `RUN dotnet publish "Web3D.Backend.csproj" -c Release -o /app/publish --no-restore`：編譯並輸出到 `/app/publish`；`-c Release` 是正式最佳化版本，`--no-restore` 表示跳過還原（上面已做過）。
- `FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS final`：第二階段換成 runtime 映像：只有執行需要的元件，沒有 SDK。
- `COPY --from=build /app/publish .`：只從第一階段取發佈輸出（dll、組態、`ModelFiles/`）。原始碼、編譯器都不會進最終映像。
- `ENV ASPNETCORE_ENVIRONMENT=Production`：環境改為正式。`Program.cs` 的 `app.MapOpenApi()` 只在 Development 掛載，寫死 Production 讓正式映像不提供 `/openapi`。
- `ENV PORT=8080`：`Program.cs` 讀 `PORT` 後以 `UseUrls("http://0.0.0.0:{port}")` 綁定，決定程式在容器內聽哪個埠。綁 `0.0.0.0`（全部網卡）才能收到容器外進來的連線；綁 `localhost` 只接受容器內部的連線。
- `EXPOSE 8080`：宣告用（寫進映像的描述資料，寫給人與工具看），不會開通任何連線。
- `ENTRYPOINT ["dotnet", "Web3D.Backend.dll"]`：容器啟動時執行的指令。JSON 陣列形式（exec form）不經 shell 轉譯，`docker stop` 送的終止訊號能直接傳到 `dotnet` 程序，才會正常收尾；寫成字串形式（shell form）會多一層 `/bin/sh`，訊號可能傳不到程式。

上面每一行若寫錯，對應的失敗如下（排查時按行號回查）：

| 寫錯 | 症狀 |
| --- | --- |
| 漏 `AS build` | `COPY --from=build` 找不到名為 `build` 的階段，建置直接失敗 |
| `WORKDIR` 之後的相對路徑放錯層 | 檔案出現在非預期的目錄，`dotnet publish` 找不到專案或輸出位置錯誤 |
| `COPY . .` 寫在 `restore` 之前 | 可以建置，但之後任何程式碼改動都會讓套件還原重跑（見下一節） |
| 綁 `localhost` 而非 `0.0.0.0` | 建置成功、容器 `Up`，但宿主機 `curl` 連線被拒（見埠一節） |
| `ENTRYPOINT` 用字串形式 | 可以執行，但 `docker stop` 的終止訊號可能傳不到 `dotnet`，停止時要等 10 秒超時才強制終止 |

## 為什麼兩階段：建置快取

映像逐條指令建置：每條指令及其輸入沒變，就重用上一次的結果（輸出中標 `CACHED`）；一旦某一層的輸入變了，該層與之後所有層全部重跑。

`COPY csproj` → `dotnet restore` 排在 `COPY . .` 之前，利用的就是這個性質：

| 改了什麼 | `COPY csproj` 層 | `restore` 層 | `COPY . .` 之後 |
| --- | --- | --- | --- |
| 只改 `.cs` | 輸入不變 → `CACHED` | 輸入不變 → `CACHED`，不必重新下載套件 | 重跑 |
| 改 `csproj`（加套件） | 輸入變了 → 重跑 | 輸入變了 → 重跑 | 重跑 |

此順序即把變動頻率低的部分排在前面。若一開始就 `COPY . .`，任何一行程式碼改動都會讓快取從 `restore` 開始全部失效。

## build context 與 `.dockerignore`

`docker build -t 名稱 .` 最後那個 `.` 是 build context：送進建置程序的目錄範圍。注意送出的是整個目錄（不只是 Dockerfile 用到的檔案），再由 `.dockerignore` 決定其中哪些檔案不送進去。本專案排除 `.git/`、`.vs/`、`**/bin/`、`**/obj/`、`**/TestResults/`、`*.user`、`*.suo`、`.env*`（保留 `!.env.example` 例外，但目前沒有範例檔）、`*.log`。

為什麼不能沒有：`bin/`、`obj/` 是宿主機（Windows）的編譯產物，被 `COPY . .` 帶進 Linux 容器，會與容器內重新編譯的產物並存，可能導致建置失敗，也可能使容器啟動宿主機的舊組件。Node 專案裡對應的是 `node_modules/`（含宿主機平台的二進位檔）與 `dist/`。機密的處理方式相同：`.env*` 一旦進了映像層就刪不掉，因此必須在建置期排除、只在執行期注入。

## 容器內外兩個埠：PORT、EXPOSE、`-p`

一次請求走過的路徑如下（由外而內）：

```
瀏覽器或前端 → 宿主機 localhost:3000 →（-p 建立的映射）→ 容器內 8080 → dotnet 監聽 0.0.0.0:8080
```

三個數字各管其中一段：

- `ENV PORT=8080`：給應用程式讀的環境變數。`Program.cs` 讀 `PORT` 後以 `UseUrls("http://0.0.0.0:{port}")` 綁定，決定程式在容器內監聽哪個埠。
- `EXPOSE 8080`：純宣告，不會開通任何連線，`-p` 的映射也不依賴它。作用是把「這個容器預期用哪個埠」寫進映像的描述資料，給人與工具看。
- `docker run -p 3000:8080`：執行時建立的埠映射。格式是 `宿主機埠:容器埠`，順序不可顛倒：寫成 `-p 8080:3000` 會把宿主機的 8080 轉給容器內的 3000，而容器內 3000 沒有程式在聽，連線同樣被拒。

`0.0.0.0` 與 `localhost` 的差別：`0.0.0.0` 表示監聽全部網卡（容器內外的連線都接受）；`localhost`（即 `127.0.0.1`）表示只接受同一台機器內部的連線。而容器內部相對宿主機就是「另一台機器」，所以綁 `localhost` 會讓 `-p` 映射進來的連線全部被拒，症狀是建置成功、容器 `Up`、但宿主機 `curl` 連不上。本專案 `Program.cs` 固定綁 `0.0.0.0`，原因已寫在程式註解（容器內的服務要接受來自外部的連線）。

容器內選 8080 而非 3000 的理由：部署平台（例如 Render）會自行注入 `PORT`，映像內的值只是直接執行容器時的預設；對外仍映射 3000，讓前端 `VITE_API_BASE_URL` 的預設值與本機 `dotnet run` 一致，都不必改。Node 對照：`process.env.PORT || 3000` 是同一個機制，差別在容器多了映射這一層。

## 環境變數注入：機密不要寫進 Dockerfile

容器需要的五個變數在執行時注入，不進映像與版控。五個變數的來源各不相同：

| 變數 | 值從哪來 | 沒設會怎樣 |
| --- | --- | --- |
| `PORT` | 本機容器固定 `8080`（與 Dockerfile 的 `ENV` 一致）；部署平台注入自己的值 | `Program.cs` 不呼叫 `UseUrls`，退回 Kestrel 預設埠，`-p` 映射的 8080 沒有程式在聽 |
| `ADMIN_PASSWORD` | 自行設定，任意非空字串；僅本機使用 | 啟動直接拋 `ADMIN_PASSWORD is not configured.`，容器 `Exited` |
| `JWT_SECRET` | 自行設定；簽發與驗證 token 共用的密鑰，建議使用長隨機字串 | 啟動直接拋 `JWT_SECRET is not configured.`，容器 `Exited` |
| `ConnectionStrings__DefaultConnection` | 自行設定；`Host=host.docker.internal` 指回宿主機的資料庫 | 啟動直接拋找不到連線字串；`/health` 正常但 `/health/db` 失敗 |
| `CORS_ORIGIN` | 自行設定；本機前端是 `http://localhost:5173`（`vite.config.ts` 未指定埠，Vite 預設即此） | 不設則不限來源（`AllowAnyOrigin`）；本機測試可不設，部署必須設 |

雙底線是 ASP.NET Core 表示巢狀鍵的方式，對應設定鍵 `ConnectionStrings:DefaultConnection`（冒號在 Linux 環境變數不能用，改寫成雙底線）。`appsettings.json` 內該鍵為空字串，正式值只能來自環境變數。

`.env.docker` 範本（存於 `Web3D.Backend/`，不進版控；尖括號內自行填寫）：

```ini
PORT=8080
ADMIN_PASSWORD=<本機管理員密碼，任意非空字串>
JWT_SECRET=<長隨機字串，簽發與驗證共用>
ConnectionStrings__DefaultConnection=Host=host.docker.internal;Port=5432;Database=<資料庫名>;Username=<使用者>;Password=<密碼>
CORS_ORIGIN=http://localhost:5173
```

`--env-file` 讀的是純 `KEY=值` 格式（同 `.env`），不是 shell 腳本。`.env.docker` 由 `.gitignore` 的 `.env.*` 涵蓋，不進版控；Render 這類平台改用服務的環境變數設定注入。

同一變數出現在多處時，生效順序為：`docker run -e`（命令列）> `--env-file`（檔案）> Dockerfile 的 `ENV`（映像內建）> 程式預設。本專案 `PORT` 同時出現在 Dockerfile 與 `.env.docker`，兩邊都寫 8080 保持一致；部署時平台注入的值會覆寫這兩個地方。

`Host=host.docker.internal`：容器內的 `localhost` 指容器自己。`host.docker.internal` 是 Docker 給的特殊名稱，解析到宿主機（Linux 主機需另外加 `--add-host=host.docker.internal:host-gateway`，Docker Desktop 內建）。

## 照做一輪：從零到清除

下面按順序執行，每步附預期結果。工作目錄一律是 `Web3D.Backend/`（build context 與 `.env.docker` 都在這）。

```powershell
# 1. 前置檢查：Client 與 Server 兩段都要有版本號（本機實測 29.9.3）
docker version
# 2. 建置：結尾出現 naming to docker.io/library/web3d-backend:latest
docker build -t web3d-backend .
# 3. 建 .env.docker：按上一節範本填五個變數
# 4. 啟動：對外 3000 對應容器內 8080
docker run -d --name web3d-backend -p 3000:8080 --env-file .env.docker web3d-backend
# 5. 驗證（四條都要 200；最後一條會下載約 7.8 MB 的 glb）
curl.exe http://localhost:3000/health
curl.exe http://localhost:3000/health/db
curl.exe http://localhost:3000/assets
curl.exe http://localhost:3000/models/materials-variants-shoe
# 6. 看日誌：Hosting environment: Production、Content root path: /app
docker logs --tail 20 web3d-backend
# 7. 進容器確認檔案：ls /app/ModelFiles 應有 glb 與 ATTRIBUTION.md
docker exec -it web3d-backend sh
# 8. 停止、刪除容器、刪除映像（依序執行，不留殘留）
docker stop web3d-backend; docker rm web3d-backend; docker rmi web3d-backend
```

第 4 步的完整選項說明與每條指令的參數見下一節指令字典；出錯時先看「出錯時怎麼查」再回來。

## 指令逐條解說

以下為本專案實際使用的指令，每條列出作用、參數、驗證方式。工作目錄一律是 `Web3D.Backend/`（build context 與 `.env.docker` 都在這）。

### `docker build -t web3d-backend .`

- 作用：讀 `Dockerfile` 並執行，產出映像。不帶 `-f` 時預設找 context 根目錄的 `Dockerfile`（本專案檔名即為 `Dockerfile`，可直接使用；Render 的預設路徑也是 repo 根目錄的 `Dockerfile`，否則用 Dockerfile Path 欄位指定）。
- 參數：`-t 名稱[:標籤]` 給映像命名，沒給標籤預設 `latest`；最後的 `.` 是 build context。
- 驗證：結尾出現 `naming to docker.io/library/web3d-backend:latest`；`docker images` 看得到該行。失敗常見原因是忘記切到 `Web3D.Backend/`（context 錯了就找不到 `Dockerfile` 與 `csproj`）。

### `docker images`

- 作用：列出本機全部映像（含大小與建立時間）。本專案 `web3d-backend:latest` 約 370 MB。
- 驗證：建置後該行出現；`SIZE` 欄即映像大小。

### `docker pull 名稱[:標籤]`

- 作用：只下載映像，不啟動。`docker build` 遇到本機沒有的基底映像（例如第一次用的 `sdk:10.0`）會自動先 pull；手動 pull 適用於先把下載走完、再開始建置的情境。`FROM` 後面的名稱（例如 `mcr.microsoft.com/dotnet/sdk:10.0`）就是 registry 上的位址：前面是倉庫位置，冒號後是標籤。
- 驗證：`docker images` 看得到該行；之後的 `docker build` 對應層直接 `CACHED`。

### `docker version` / `docker info`

- 作用：`version` 顯示 Client 與 Server 的版本，兩段都要有才算 Docker 正常運作；Server 缺失通常是 Docker Desktop 沒開（Windows 常見錯誤 `error during connect` 即此原因）。`info` 顯示容器與映像的數量、儲存與網路狀態，出問題時把這份貼給別人看。
- 驗證：本機實測 `Client=29.9.3 Server=29.9.3`。

### `docker history web3d-backend`

- 作用：按層列出映像由哪些指令疊成、每層多大（含基底映像的層）。前面「圖層」一節的說法可以用這條指令親自驗證：`COPY --from=build` 那層即發佈輸出的大小；修改 Dockerfile 重建後，未變動的層顯示沿用。

### `docker run -d --name web3d-backend -p 3000:8080 --env-file .env.docker web3d-backend`

- 作用：從映像啟動一個容器。指令末尾的 `web3d-backend` 為映像名稱，其餘皆為選項。
- 參數：`-d` 背景執行（不加就佔住終端機，關掉終端機程式就結束）；`--name` 給容器命名（logs、stop、exec 都用名字即可，不必查 ID）；`-p 宿主機:容器` 埠映射（順序是外在內前、容器在後）；`--env-file` 注入環境變數。
- 驗證：`docker ps` 看到該行 `Up`；`curl.exe http://localhost:3000/health` 回 `{"status":"ok"}`。
- 注意：名稱不能重複——同名容器存在（含已停止）會回 `Conflict`，先 `docker rm` 再執行。

### `docker ps` / `docker ps -a`

- 作用：列出容器。`docker ps` 只列執行中；`docker ps -a` 全部（含已停止，用來查 `Exited` 的原因與舊容器佔用名稱）。

### `docker logs --tail 20 -f web3d-backend`

- 作用：看容器的標準輸出（ASP.NET Core 的日誌都印在這）。本專案在日誌裡可以看到 `Hosting environment: Production`、`Content root path: /app`、`[API] GET /health 200 135ms`。
- 參數：`--tail 20` 只看最後 20 行（長時間執行時先看尾段）；`-f` 持續跟隨（等同 `tail -f`，`Ctrl+C` 離開，不會停容器）。

### `docker exec -it web3d-backend sh`

- 作用：在執行中的容器裡開一個互動式 shell。用途是確認檔案與目錄，例如 `ls /app/ModelFiles`（確認 glb 是否隨 publish 一併輸出），或 `cat /app/appsettings.json`。
- 參數：`-i` 保持輸入、`-t` 配置終端機，兩者合起來才是可互動的 shell；實測基底映像（`aspnet:10.0`）同時有 `bash` 與 `sh`，寫 `sh` 可攜性最高。
- 離開用 `exit`；離開不會停容器（`exec` 只開啟額外程序，不影響主程序）。

### `docker stop web3d-backend` / `docker start web3d-backend`

- 作用：`stop` 送終止訊號讓程式收尾（預設等 10 秒後強制），等同對程式按 `Ctrl+C`；`start` 重啟已停止的同名容器（設定、環境變數都在，不需重新執行 `run`）。

### `docker rm web3d-backend` / `docker rmi web3d-backend`

- 作用：`rm` 刪停止的容器（容器內的暫存變更一起消失，映像不受影響）；`rmi` 刪映像。
- 順序有依賴：有容器在用就不能刪映像，先 `rm` 容器再 `rmi`；執行中容器要先 `stop` 才能 `rm`。
- 反覆建置會留下無人使用的中間映像（`docker images` 看到多個 `<none>` 即是）。`docker system prune` 可以一次清除這類殘留，但它同時會清除已停止的容器、未使用的網路與建置快取，執行前先確認沒有要保留的已停止容器。

## 出錯時怎麼查

按症狀選入口，不必從頭重建：

1. **建置失敗**：看輸出中第一個沒有 `CACHED`、以 `ERROR` 結尾的 `=> [...]` 步驟，那就是正在執行的 Dockerfile 指令。常見原因：工作目錄不是 `Web3D.Backend/`（context 錯了就找不到 `Dockerfile` 與 `csproj`）；`COPY` 的來源檔名寫錯；`dotnet publish` 的編譯錯誤（這類錯誤與容器無關，在宿主機 `dotnet build` 也會出現）。
2. **容器立刻 `Exited`**：`docker ps -a` 看 `STATUS` 欄的 exit code，再 `docker logs web3d-backend` 看最後幾行。本專案啟動期檢查缺什麼就拋什麼：`ADMIN_PASSWORD is not configured.`、`JWT_SECRET is not configured.`、找不到連線字串。補上對應變數後 `docker rm` 舊容器再 `run`（建新容器最乾淨：`start` 不會重讀修改後的環境變數設定）。
3. **宿主機 `curl` 連不上**：先 `docker ps` 看 `PORTS` 欄有沒有 `0.0.0.0:3000->8080/tcp`。沒有該行表示 `-p` 沒寫或寫錯；有該行仍連不上，進容器內部驗：`docker exec web3d-backend bash -c 'exec 3<>/dev/tcp/127.0.0.1/8080 && echo 容器內可連 || echo 容器內不通'`（用 `bash` 內建的 `/dev/tcp` 探測，不依賴容器內有無 curl）。容器內可連、宿主機不通 → 映射或防火牆問題；容器內也不通 → 程式沒在聽（檢查 `PORT` 與綁定位址）。
4. **`/health` 通但 `/health/db` 失敗**：連線字串問題。檢查 `Host` 是不是寫成 `localhost`（容器內的 `localhost` 是容器自己，要用 `host.docker.internal`）、帳號密碼是否正確、資料庫服務是否在執行。
5. **`docker stop` 卡住很久**：`stop` 先送終止訊號等程式收尾（預設等 10 秒），超時才強制終止。正常收尾的程式（本專案 `ENTRYPOINT` 用 exec form，訊號直達 `dotnet`）幾秒內就會停；每次都等滿 10 秒表示訊號沒傳到程式或收尾被卡住。若需立即終止可用 `docker kill` 直接強制終止，但正在處理的請求會被中斷。

## 實測數字（2026-11-25）

- 映像 `web3d-backend:latest` 370 MB（`docker images` 實測）；容器 `docker ps` 顯示 `Up`、`0.0.0.0:3000->8080/tcp`。
- `GET /health` 200 `{"status":"ok"}`；`GET /health/db` 200（`durationMs` 實測 131 與 526，暖機狀態不同）；`GET /assets` 200 且回 2 筆；`GET /models/materials-variants-shoe` 200 且 7,833,592 bytes。
- 容器內 `id -u` 為 0（root）、`/app/ModelFiles/` 有 glb 與 `ATTRIBUTION.md`、同時有 `bash` 與 `sh`。

## 常見問題

1. **容器內 `localhost` 是容器自己**：連到宿主機的資料庫要用 `host.docker.internal`（Linux 主機再加 `--add-host=host.docker.internal:host-gateway`，Docker Desktop 內建）。寫成 `localhost` 會連上容器自己、連線被拒。
2. **程式綁 `127.0.0.1` 會讓 `-p` 失效**：`127.0.0.1` 只接受同一台機器內部的連線，而容器相對宿主機就是另一台機器。症狀是容器 `Up` 但宿主機連不上。本專案 `Program.cs` 固定綁 `0.0.0.0`，就是為了避免這個坑。
3. **`-p` 的順序是宿主機在前、容器在後**：`-p 3000:8080` 表示宿主機 3000 轉容器 8080。寫反成 `-p 8080:3000` 不會報錯，但連 8080 會得到連線被拒（容器內 3000 沒有程式在聽）。
4. **重複使用同名容器會回 `Conflict`**：`docker run --name X` 之前先以 `docker ps -a` 確認是否有同名舊容器。
5. **`bin/`、`obj/` 沒排除的後果**：帶進容器後與容器內重新編譯的產物並存，可能執行到宿主機（Windows）建置的舊組件。
6. **`Failed to determine the https port` 不是錯誤**：僅綁定 http 時 `UseHttpsRedirection` 的一次警告，請求仍照常處理。
7. **啟動時兩行 `Cannot load library libgssapi_krb5.so.2`**：Npgsql 嘗試載入 Kerberos 支援，`aspnet:10.0` 映像未含該函式庫。連線本身不受影響（`/health/db` 回 200）；要消除需在 final 階段安裝 `libgssapi-krb5-2`，屬 Dockerfile 變更。
8. **`latest` 標籤會變**：沒寫標籤預設 `latest`，而 `latest` 只是「最後一次建置」的別名。同一條 Dockerfile 隔一段時間重建，基底映像可能已更新，結果不再完全相同；要鎖定需用 digest，待部署流程定案再補。
9. **映像以 root 執行（Dockerfile 沒有 `USER` 指令）、沒有 `HEALTHCHECK`、基底用浮動標籤 `10.0`**：要等部署流程定案再補。

## `docker compose` 的定位

本專案只有一個容器，一條 `docker run` 就夠，不需要 compose。compose 是「一次啟動多個容器並讓它們互連」的工具（例如同時啟動後端與資料庫、並共用一個網路），等服務數量增加再引入。

## 與其他主題的關係

- [dotnet-project.md](./dotnet-project.md)：`dotnet publish` 的產物是什麼、複製規則如何把 `ModelFiles/` 帶進發佈輸出——Dockerfile 第二階段取走的正是這些檔案。
- [模型檔託管](./static-files.md)：`ModelFiles/` 白名單路由的實際案例；容器內 `/app/ModelFiles/` 的內容來源見該篇。

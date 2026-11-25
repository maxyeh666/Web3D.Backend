# Stage 1：使用 SDK 編譯與發佈
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build

WORKDIR /src

COPY ["Web3D.Backend.csproj", "./"]

RUN dotnet restore "Web3D.Backend.csproj"

COPY . .

RUN dotnet publish "Web3D.Backend.csproj" \
    -c Release \
    -o /app/publish \
    --no-restore

# Stage 2：只保留執行所需的 Runtime
FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS final

WORKDIR /app

COPY --from=build /app/publish .

# 容器內部使用 8080，Render 也會透過 PORT 指定埠號
ENV ASPNETCORE_ENVIRONMENT=Production
ENV PORT=8080

EXPOSE 8080

ENTRYPOINT ["dotnet", "Web3D.Backend.dll"]
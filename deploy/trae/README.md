# 部署到 Trae 站点

这个目录是可以直接交给 Trae「一键部署」的完整工程：

- `public/`：`flutter build web --release` 的产物（自托管 canvaskit，不依赖 gstatic）
- `server.mjs`：静态托管 + 同源反代（`/api`、`/pp`、`/audio`、`/img`、`/json`），等价于本地开发的 `tool/dev_proxy.mjs`
- `package.json`：`npm start` 即 `node server.mjs`，端口读 `PORT`

## 为什么不能当「静态网页」部署

B 站接口与 CDN 音频需要特定 UA / Referer，且不返回 CORS 头；苹果播客接口同样没有 CORS 头。纯静态托管没有服务端，浏览器直连会被拦，页面能开但内容全空。所以必须按 **动态应用（FunctionWeb）** 部署，让 `server.mjs` 一起跑起来。

## 步骤

1. Trae 打开本目录（`deploy/trae`），安装并启用「一键部署」插件，登录。
2. 对话里说：**把这个项目部署成站点**，类型会被识别为 FunctionWeb（Node.js，`npm start` 启动）。
3. 访问范围选「任何拥有链接的人」，部署完成后拿到的就是公开链接。
4. 改了前端后重新 `flutter build web`，再 `rsync -a --delete build/web/ deploy/trae/public/`，然后重新部署即可更新线上版本。

## 本地自测

```bash
cd deploy/trae
npm start            # 默认 :8080，端口用 PORT 覆盖
curl localhost:8080/__health
```
# 用 GitHub Actions 编译 XVideoMax.dylib（不需要装 Git / Theos）

前提：有一个 GitHub 账号（免费即可），浏览器能上 github.com。仓库内容就是本目录：`.github/`、`XVideoMax/`、`README.md`。

## 第 1 步：新建空仓库

1. 打开 https://github.com/new
2. Repository name 填 `xvideomax`（随便取）
3. 选 Public 或 Private 都行
4. **不要**勾选 "Add a README file"、".gitignore"、"license"（保持完全空仓库）
5. 点 **Create repository**

## 第 2 步：用网页创建 workflow 文件

1. 在新仓库页面点 **Add file → Create new file**
2. 文件名输入：`.github/workflows/build.yml`（斜杠会自动建目录）
3. 把本目录 `.github/workflows/build.yml` 的内容整个复制粘贴进去
4. 点右上 **Commit changes…** → **Commit changes**

这一步一提交，Actions 就会自动开始跑（因为 workflow 是 `on: push`）。

## 第 3 步：上传其余文件

1. 仓库首页点 **Add file → Upload files**
2. 打开资源管理器，进入本目录（`D:\AI\dsh工作区\tweak`），把 **`XVideoMax` 文件夹** 和 **`README.md`** 拖进网页的上传区域
   - 注意拖的是文件夹本身，不要先把里面的文件拖散
3. 点 **Commit changes**

## 第 4 步：取 dylib

1. 仓库页面上方点 **Actions**
2. 左边选 **Build XVideoMax.dylib**，点最新一次运行（绿色/黄色圆点）
3. 等它变绿（约 2–5 分钟）
4. 页面底部 **Artifacts** 区域下载 **XVideoMax-dylib**
5. 解压得到 `XVideoMax.dylib`

## 第 5 步：注入并签名安装

- Sideloadly：选 ipa → Advanced Options → 点 `+` 添加 `XVideoMax.dylib` → 开始签名安装
- 或用 Esign/锤子等：签名页「注入 dylib」添加，再重签安装
- 已打过主程序补丁的 `X_12.50_NFB_vqm_max.ipa` 也可以直接注入这个 dylib，两者不冲突

## 常见问题

| 现象 | 处理 |
|---|---|
| Actions 里没有运行 | 确认 workflow 文件路径是 `.github/workflows/build.yml`，且提交到了默认分支 |
| 构建报 `THEOS is not set` | `theos-action` 步骤没执行成功，点开日志看错误；通常是 runner 网络问题，重跑一次 |
| `make` 报 SDK 找不到 | 把 `XVideoMax/Makefile` 里的 `TARGET` 改成 `iphone:clang:latest:14.0` 再提交 |
| Artifacts 是空的 | 看 "Locate dylib" 步骤的输出，确认 dylib 实际路径，再改 upload 的 path |
| 下载的 artifact 是 zip 套 zip | GitHub 的 artifact 下载本来就是一个 zip，解压后里面是 `.theos/obj/XVideoMax.dylib` |

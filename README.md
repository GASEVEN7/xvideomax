# XVideoMax —— 让 X 视频起播就是最高码率（dylib）

## 它做什么

| # | Hook | 作用 |
|---|------|------|
| 1 | `-[AVPlayerItem setPreferredPeakBitRate:]` | 恒传 `0.0`，即不设码率上限 |
| 2 | `-[AVURLAsset initWithURL:options:]` / `+URLAssetWithURL:options:` | URL 是 `.m3u8` 时，同步抓主播放列表，解析 `#EXT-X-STREAM-INF`，把 URL 改写成 `BANDWIDTH` 最大的那一路**变体播放列表**，再用它创建 asset |

第 2 条是解决「HLS 起播先糊后清」的关键：把主列表（master playlist，含多档变体）换成单档变体列表后，AVPlayer 只有这一个码率可选，起播即最高档。第 1 条负责去掉 App 层设置的上限。

结果按 URL 缓存，每条视频只多抓一次播放列表（2.5 秒超时），不会反复请求。

建议和已经打好的主程序补丁（`X_12.50_NFB_vqm_max.ipa`：`currentValue=2`、`isHighQuality=YES`、`preferredPeakBitRate=0`、mp4 变体预算 1e8）一起用——主程序补丁管 mp4 变体，本 dylib 补 HLS 那部分。

## 编译

本机（Windows）没有 iOS 工具链，两条路：

### A. GitHub Actions（不需要 Mac / WSL）

1. 把 `tweak/` 目录整个推到一个 GitHub 仓库（`.github/workflows/build.yml` 要放在仓库根目录下的 `.github/workflows/`）。
2. push 后在 Actions 里等 `Build XVideoMax.dylib` 跑完（用 [theos-action](https://github.com/Randomblock1/theos-action) 自动装 Theos + iOS SDK）。
3. 下载产物 `XVideoMax-dylib`，里面是 `.theos/obj/XVideoMax.dylib`。

### B. 有 Mac / Linux（含 WSL）

```bash
git clone --recursive https://github.com/theos/theos.git ~/theos
export THEOS=~/theos
# 下载 iPhoneOS SDK 放进 ~/theos/sdks/
cd tweak/XVideoMax
make            # 产物 .theos/obj/XVideoMax.dylib
```

## 注入 + 安装

1. 用 Sideloadly（Advanced 里加 dylib）或 Esign（签名页「注入 dylib」）把 `XVideoMax.dylib` 注入到 X 的 ipa；
2. 重新签名安装；
3. 已打过主程序补丁的包里注入也行（补丁和 hook 互不冲突）。

## 已知限制

- 只对 **HLS（m3u8）** 播放生效；mp4 直链的由主程序补丁负责。
- 抓主播放列表是同步的（2.5 秒超时），首次播放个别视频可能多几十到几百毫秒延迟。
- 若服务端给的最高变体本身就是低码率，或无高码率变体，这个方法也无解。
- 代码是按反汇编结论写的，**未在真机上编译验证过**；若编译或运行有报错，把错误贴回来，我改。

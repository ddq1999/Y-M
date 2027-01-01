# Y M — iOS / iPadOS 18+ 多源无损音乐播放器

原生 **SwiftUI**（iPhone / iPad 自适应）+ 内嵌 **LenoLang 纯 C 虚拟机** + **LenoMusicSources 音源热更新**。
通过 **Codemagic** 编译产出未签名 `.ipa`，可使用 **全能签** 签名安装到 iPhone 与 iPad。

## 核心特性

- **Apple Music 风格原生界面**：
  - iOS 18 `MeshGradient` 封面主色流体动态背景
  - iPhone 底部悬浮毛玻璃迷你播放条 + iPad 自适应侧边栏分栏布局
  - 全屏「正在播放」与 iPad 左右分栏（左封面控制 / 右逐字歌词）
- **逐字歌词（`.lrcx`）与双语翻译**：
  - 支持 `<start,dur>` 逐字进度渲染、高斯景深虚化、点击任意行跳转播放
  - 支持「双语 / 原文 / 译文」切换
- **内嵌 LenoLang 纯 C VM（零服务器、无 JIT）**：
  - 静态链入 `libcurl + mbedTLS`、`crypto_native`、`zlib_native` 与 `libiconv`
  - 启动自动加载并解密 `plugins/sources.bin`（`LMSRC001` + AES-128-CBC + ABI=2）
  - 完整保留 **酷我 / 网易云 / 酷狗 / QQ / 音乐库** 5 大音源
- **音源热更新与回滚**：
  - 后台静默拉取上游 `Gitee` / `GitHub` 的 `sources-manifest.json` 与 `sources.bin`
  - 解密 + 字节码校验 + `abi() == 2` 验证通过后原子替换，并保留 `.bak` 支持一键回滚
- **资料库与离线下载**：
  - `SwiftData` 本地存储：我喜欢的音乐、自建歌单、最近播放、离线音频与歌词
  - 后台播放、锁屏封面、媒体键控制、AirPlay

## 构建（Codemagic）

本仓库根目录包含 `codemagic.yaml`，关联仓库后选择 `ym-unsigned-ipa` 工作流触发构建即可产出 `build/ipa/YM-unsigned.ipa`。

## 说明与致谢

- 音源模块、协议设计与虚拟机源码来自 [cheng8214/LenoMusic](https://github.com/cheng8214/LenoMusic)、[cheng8214/LenoMusicSources](https://github.com/cheng8214/LenoMusicSources)、[cheng8214/LenoLang](https://github.com/cheng8214/LenoLang) 与 [cheng8214/LenoMoudleSrc](https://github.com/cheng8214/LenoMoudleSrc)。
- 本项目仅供个人学习、试听与已购内容管理，请遵守各平台服务条款与相关版权法规。

# 句屿 · SentenceIsle

原生 SwiftUI 句子练习 App。看场景、听整句、主动回忆，再由 FSRS 6 排复习。iOS 17+。首页可左右滑动或点箭头换句，点「发音」直接离线朗读，点「查看详情」打开当前句的练习；中文默认隐藏，可用「显示译文」展开。右上角「设置」里可以打开「新句范围」或「学习记录」，每日新句目标可在学习记录中调整。

## 运行

打开 `SentenceIsle.xcodeproj`，选择 iPhone 模拟器，运行 `SentenceIsle`。不要直接重生已签名的项目；如用 `xcodegen generate`，先保存手工配置的签名团队和 Capabilities，生成后核对差异。依赖是固定版本的 Swift FSRS；无服务端。测试使用同一 scheme。

Bundle ID：`com.tobyjow.app.sentenceisle`。更名前的开发 App 使用不同 Bundle ID；句屿从空白本机进度开始，不做开发数据迁移。

## Poteto 实现顺序

1. **内容先行。** 完整导入固定 Word Atlas 版本的 7,298 个词条；每词使用第一条例句、原配图及对应录音。保留 19 个主题与 A1–C2 难度，不按考试筛选。包内测试检查图片可解码、MP3 可读取。配图是词条的场景参考，不是每个句子单独绘制。
2. **闭环最小化。** 每日新句默认 5 个，可设 1–20 个，复习先看提示和图，揭晓后选四档，也可设置先听再揭晓。使用稳定句卡 ID 与追加式复习事件；SQLite 是本机真相，FSRS 状态从按时间和 ID 排序的事件确定性重建。同一难度的新句轮换主题，保留短间隔到期，暂不加手动背词、帐号或星图。
3. **同步独立验证。** SQLite 不放入 iCloud Drive。CloudKit 私有记录按事件 ID 去重、合并双方记录；默认本地构建不启用 iCloud，当前只同步复习事件，不上传词库或媒体。
4. **验收再扩充。** 跑素材、每日配额、漏记、重复同步合并和重启测试。可按主题、难度筛选新句；到期复习不受筛选影响。设置可导出 JSON 学习记录，恢复时合并，不覆盖或重复保存；每日目标、筛选偏好和素材不在备份中。现版不按考试组织，也不是官方题库。

## iCloud 签名

不需要购买、登录或变更账户即可运行本地模式。要联调真实同步，在开发者账户启用 App ID 的 iCloud/CloudKit capability 并绑定自己的容器，再将 `Config/Local.xcconfig.example` 复制为已忽略的 `Config/Local.xcconfig`，填写 Team ID 与匹配的容器标识。签名后在 App 设置中主动开启。开发环境创建 `SentenceReview` 记录后，正式版发布前要部署生产 CloudKit schema。双设备验收：两边离线分别评价同一句，恢复网络后同步，两条记录各保留一次，最终到期时间相同。不得把模拟的 SQLite 合并测试视为 CloudKit 实机验收。

## 素材授权

**Word Atlas contributors — [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)**。原仓库：[designfuchen/word-atlas](https://github.com/designfuchen/word-atlas)。选取并重编排；原句、中文、图像及录音未改。来源版本见 `Content/deck.json`，上游授权文档在 `Content/WORD_ATLAS_LICENSE.md`。可运行 `python3 Scripts/import_atlas.py` 重新导入固定版本。上游内容由 AI 生成，未逐条人工审校。

首发前仍需做的工作见 [发布检查表](Docs/Release-Checklist.md)。

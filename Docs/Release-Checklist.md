# 句屿：首发验收

现版完整使用固定版本 Word Atlas 的 7,298 个词条，以配图句子、整句朗读和 FSRS 复习为主。沿用 19 个主题、六档 CEFR 难度，不按考试分类。原图与首句朗读随包保存，开发归档 App 本体约 403 MB；商店实际下载大小需等正式上传后核实。旧 Bundle ID 的归档、IPA 和截图不用于句屿上架。旧版 Build 1 IPA 已移至 `Release/Legacy/`，文件名标注 `DO-NOT-UPLOAD`。

## 本机门槛

- iPhone 和 iPad：新句、按主题及难度筛选、调整每日目标、听原句、评分、重启保留记录、设置中的隐私说明。大字号验证主目标、复习和设置可操作。
- 真实归档：运行 `python3 Scripts/check_release.py /path/to/SentenceIsle.xcarchive --version 1.0.0 --build 10`（替换为本次发布的版本与构建号）。对含 App Store 分发配置描述文件的归档可加 `--distribution`。
- 最终 IPA：对计划上传的准确文件运行 `python3 Scripts/check_release.py /path/to/SentenceIsle.ipa --version 1.0.0 --build 10`。检查包签名、匹配的 App Store 分发配置、完整词库版本、素材字节和离线配置。这个命令只在本机校验，不是 App Store Connect 审核。
- 截图：取 iPhone 17 Pro Max 和 13 英寸 iPad Pro 的原尺寸界面，不拉伸、不把候选效果图当成截图。上架素材用最终构建重拍。
- 在 App Store Connect 填入 [隐私与支持信息](https://developer.apple.com/app-store/review/)，材料草稿在 `Release/`。支持页必须有确认可公开的联系信息，隐私页与发布包中的数据行为一致。
- 如面向中国大陆分发，在 App Store Connect 核实 [中国大陆合规申报](https://developer.apple.com/help/app-store-connect/manage-compliance-information/view-china-mainland-compliance-information)，按该 App 记录所需提供备案或其他材料。离线运行不等于免备案。

## iCloud 必验

已经有私有 CloudKit 适配器，但开发归档默认没有容器权限，不代表同步通过。启用前须有明确的 App ID、团队、容器和签名配置；用同一 Apple 账户的两台真机分别离线评分，复网后验证去重、到期收敛和重试。另需验证同步中关闭开关、切换 Apple 账户及持有者边界。生产 schema 部署后还要验收 TestFlight 构建。不要把 SQLite 合并测试当成 CloudKit 实机证明。

若确认先发布离线版，商店文案不宣传 iCloud；不要把调试容器顺带带入正式归档。

## App Store Connect

有本地开发归档不等于有发行签名。仅在团队和签名配置可用后，用 `xcodebuild -exportArchive -archivePath … -exportPath … -exportOptionsPlist Release/ExportOptions-AppStore.plist` 导出。该模板只做本地导出，不上传。导出到以版本及构建号命名的目录，并通过上面的最终 IPA 校验。确认版本、构建号、年龄分级、出口合规、可用地区、公开隐私和支持 URL 后再过 TestFlight；用户明确要求后才上传或提交。

## 以后再做

收藏、学习提醒和统计不是离线首发门槛。不要为了上架增加账号、排行榜或依赖服务器的功能。

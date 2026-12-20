# TimeWeave · 时序

一个使用 SwiftUI 构建的原生 iOS 时间记录应用，支持 iOS 16 及以上。核心记录功能无需账号、后端或第三方依赖；AI 分析可选连接独立的 selfweave-agent 服务。

## 已实现

- **记录**：按日期查看环形饼图、分类时长和记录列表；点击开始进行实时计时，点击结束后在页面内自绘确认面板中调整时间、选择分类并确认，也可编辑或删除历史时间段。
- **统计**：最近 7／30 天总时长与每日趋势；点击分类查看每日时长曲线、0–23 时累计分钟柱状图和每日明细。
- **分类**：初始提供工作、阅读、睡觉、其他；支持新增、改名、换颜色、删除。使用中的分类删除前必须选择迁移目标，至少保留一个分类。
- **本地保存**：记录与分类写入 App 的 Application Support/TimeWeave/ledger.json，重启后保留；卸载会删除本地数据，当前没有云同步或导出。

## 统计规则

每条记录只能选择一个分类。结束时间必须晚于开始时间且不能晚于现在，记录不能重叠，相邻端点允许。跨午夜记录按各天实际时长统计，跨小时记录按小时拆分。自然日按设备当前时区划分，并处理夏令时。

每日饼图以完整自然日为分母，包含「未记录」；今天尚未发生的部分单独显示为「尚未到来」。分类统计折线图单位为小时；小时分布柱图显示所选区间各小时的累计分钟。空数据不会自动填充示例记录。

## 在 Xcode 运行

1. 用 Xcode 26.3 或更高版本打开 `TimeWeave.xcodeproj`。
2. 选择 Scheme `TimeWeave` 和一台已安装系统的 iPhone Simulator。
3. 按 `Command-R`，进入「记录／统计／分类」三个页面。
4. 在记录页点击「开始」启动计时，底部卡片会持续显示时长；点击卡片右侧的「结束」进入自绘确认面板（不是系统表单），选择分类后保存。同日记录默认折叠日期控件，需要时可点「调整日期」；点击已有记录可编辑或删除。

真机运行：在 Xcode 的 Settings > Accounts 登录 Apple 账户，连接并信任 iPhone，启用开发者模式，在 Signing & Capabilities 选择自己的 Team，选择该手机后运行。工程不包含个人签名身份。

## 远端 AI 时间分析

进入「统计 → AI 分析近 7／30 天 → 右上角服务设置」。App 默认使用 `https://api.super-vivian.top`，只允许 HTTPS 远端域名和可选端口。升级时保留已有远端地址和该地址绑定的钥匙串凭证，忽略旧版本地服务选项。缺少凭证、网络失败或鉴权失败时直接提示，绝不改用手机或 Mac 上的分析服务。

App 先请求 `GET /v1/capabilities`。支持对话时，可连续追问、切换对话、管理记忆，使用稳定的 `message_id` 向 `/v1/conversations/{id}/inputs` 提交。服务明确返回 `conversations=false` 时，在同一远端使用 `POST /v1/analysis`，每次提问独立处理。模型只收到问题、统计范围、时区、总分钟、分类名称及分钟、每日日期及分钟。原始记录、备注和记录 UUID 不进入 AI 请求。模型密钥只配置在服务器上。

服务令牌是 SelfWeave 的 Bearer 令牌。地址按 origin 区分，留空保留该地址已有的令牌。请勿填写阿里云 AK 或模型密钥。扫码配对或更换凭证后，App 取消在途请求并清空旧结果，已到达服务端的请求无法撤回。

个人 ECS 启用设备配对后，可在 Mac 使用已经配置好的阿里云 Workbench CLI 生成二维码：

```sh
bash scripts/pair-iphone.sh <地域> <实例ID> https://api.super-vivian.top
```

确认 App 的远端地址一致，点「扫码配对」，在五分钟内扫描。配对后同一设备继续使用钥匙串凭证；更换设备、清除或撤销凭证后再配对。脚本依赖 Mac 上的 `jq`，管理令牌只在 ECS 上读取。未启用配对的旧服务可以继续手动配置令牌。

所有请求拒绝 HTTP 重定向；远端不支持明文 HTTP，不绕过 TLS 证书校验。UserDefaults 仅保存服务地址等非敏感设置；Keychain 使用设备本地、解锁时可用的保护，不通过 iCloud 同步。重新安装可能仍保留同签名 App 的钥匙串条目，需要撤销时显式删除或轮换服务端令牌。

远端服务的产品级启动方式：

```sh
export SELFWEAVE_SERVER_ACCESS_TOKEN="至少32个可见ASCII字符的随机令牌"
go run ./cmd/selfweave-server --listen 0.0.0.0:8787 --state-dir .selfweave
```

同一部署的 Token 对应稳定的远端数据空间，轮换 Token 不改变已有对话归属。当前没有账号系统或跨服务自动同步。

测试设置页的远端令牌功能时应使用签名的模拟器构建（Xcode 默认即可）；`CODE_SIGNING_ALLOWED=NO` 仅用于编译检查，未签名 App 调用 Keychain 会报 `-34018`。模拟器 UI 验证可指定 `CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM=<自己的 Team>`；不要关闭钥匙串保护来迁就未签名测试。

UI 验证在独立模拟器使用历史命名的 `TimeWeaveLocalAnalysis` scheme。无需启动本地服务。成功分析用例需要已配对的专用测试账号，会向远端发送测试统计。未配置凭证的模拟器可以运行以下设置检查。

```sh
xcodebuild -project TimeWeave.xcodeproj -scheme TimeWeaveLocalAnalysis \
  -destination 'platform=iOS Simulator,id=<模拟器的 UDID>' \
  -only-testing:TimeWeaveLocalAnalysisTests/LocalAnalysisUITests/testOnlyRemoteServiceIsOffered test
```

## 自动验证

核心模型由 App 和 Swift Package 共用，测试不需要模拟器：

```sh
swift test
```

测试覆盖重叠与邻接时间、编辑排除自身、无效和未来时间、跨午夜、小时切分、23／25 小时夏令时日、分类迁移与重命名、本地文件往返、损坏文件保护、未知版本及写入失败。

未签名的两套 SDK 编译：

```sh
xcodebuild -project TimeWeave.xcodeproj -scheme TimeWeave -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project TimeWeave.xcodeproj -scheme TimeWeave -sdk iphoneos -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## 当前范围

支持可跨重启恢复的实时计时与事后补录；计时由持久化时间戳计算，不依赖后台常驻任务。暂不包含提醒、Live Activity、桌面组件、账号、同步或导入导出。App Icon 暂沿用第一期的默认图标，资源目录尚未加入编译。

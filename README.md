# TimeWeave · 时序

一个使用 SwiftUI 构建的原生 iOS 时间记录应用，支持 iOS 16 及以上。支持离线记录、按账号同步和远端 AI 时间分析。远端功能使用独立的 selfweave-agent 服务。

## 已实现

- **记录**：按日期查看环形饼图、分类时长和记录列表；点击开始进行实时计时，点击结束后在页面内自绘确认面板中调整时间、选择分类并确认，也可编辑或删除历史时间段。
- **统计**：最近 7／30 天总时长与每日趋势；点击分类查看每日时长曲线、0–23 时累计分钟柱状图和每日明细。
- **分类**：初始提供工作、阅读、睡觉、其他；支持新增、改名、换颜色、删除。可点列表右侧垃圾桶或编辑页的删除按钮。使用中的分类删除时需选择迁移目标，至少保留一个分类。
- **账号与同步**支持用户名、密码登录。分类、记录和备注按账号自动同步，离线修改写入本机，换机后可登录恢复。

## 统计规则

每条记录只能选择一个分类。结束时间必须晚于开始时间且不能晚于现在，记录不能重叠，相邻端点允许。跨午夜记录按各天实际时长统计，跨小时记录按小时拆分。自然日按设备当前时区划分，并处理夏令时。

每日饼图以完整自然日为分母，包含「未记录」；今天尚未发生的部分单独显示为「尚未到来」。分类统计折线图单位为小时；小时分布柱图显示所选区间各小时的累计分钟。空数据不会自动填充示例记录。

## 在 Xcode 运行

1. 用 Xcode 26.3 或更高版本打开 `TimeWeave.xcodeproj`。
2. 选择 Scheme `TimeWeave` 和一台已安装系统的 iPhone Simulator。
3. 按 `Command-R`，查看「记录／统计／分类／账号」四个页面。
4. 在记录页点击「开始」启动计时，底部卡片会持续显示时长；点击卡片右侧的「结束」进入自绘确认面板（不是系统表单），选择分类后保存。同日记录默认折叠日期控件，需要时可点「调整日期」；点击已有记录可编辑或删除。

真机运行：在 Xcode 的 Settings > Accounts 登录 Apple 账户，连接并信任 iPhone，启用开发者模式，在 Signing & Capabilities 选择自己的 Team，选择该手机后运行。工程不包含个人签名身份。

## 账号与同步

1. 在「账号 → 注册」输入用户名和密码。个人部署只允许已配对设备注册，已有配对可直接使用。首次配对请在「账号 → 服务设置与扫码配对」操作。用户名为 3 至 32 个英文字母、数字、短横线或下划线，不区分大小写。密码为 10 至 128 个字符。换手机后可直接登录，无需再次配对。
2. 旧版本机数据尚未关联账号。首次登录空白账号后，在添加其他记录前点击「导入本机账本」，核对目标账号并确认。导入会将原本机账本移入该账号，原文件归档到该账号本机目录。正在计时时请先结束。云端已有数据时会自动拉取，未归属的本机账本仍可在退出账号后查看。
3. 如希望沿用旧配对身份，点「使用原配对账号同步」。此身份由所有原配对设备共享。个人账号有单独的账本、对话和记忆。登录个人账号不会撤销设备配对。
4. 登录后可在「账号」查看同步状态及错误，或点「立即同步」。离线修改会在下次同步时上传。退出只撤销当前登录会话，待上传数据留在本机，重新登录原账号后继续。若服务不可达，可选择仅退出这台设备，此时服务器会话将在到期后失效。

### 数据与冲突处理

未登录时本机账本位于 `Application Support/TimeWeave/ledger.json`。登录后按 HTTPS 服务地址和账号隔离本机缓存。每次修改把数据、云端版本和待上传状态一起原子写入，随后合并短时间内的修改并发起同步。启动、回到前台和手动同步时也会检查远端。连接中断后在 App 运行期间每 30 秒重试，系统挂起 App 时不保证后台传输。卸载会删除未同步数据。

同步接口 `/v1/ledger` 保存整份账本，单次上限 3 MiB。上传包含分类、记录时间、UUID 及备注，当前计时只在本机保存。服务器按认证身份隔离账本，使用私有文件保存明文数据。AI 接口使用单独的聚合统计，不会读取账本文件。

本机没有待上传修改时采用云端新版本。两端都已更改时，暂停自动覆盖，在「账号」选择保留本机或云端的整份账本。另一份独有的修改可能丢失。上传前校验账号和基准版本，版本变化时重新核对。当前没有自动逐条合并、历史版本恢复或跨服务迁移。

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
go run ./cmd/selfweave-server --listen 127.0.0.1:8787 --state-dir .selfweave --enable-device-pairing
```

由 HTTPS 反向代理转发至服务端口。不要传入 `--analysis-only`，该选项会关闭多轮对话和记忆。升级时保留服务状态目录，修改部署前备份该目录。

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

支持可跨重启恢复的实时计时与事后补录；计时由持久化时间戳计算，不依赖后台常驻任务。暂不包含提醒、Live Activity、桌面组件或通用文件导入导出。App Icon 暂沿用第一期的默认图标，资源目录尚未加入编译。

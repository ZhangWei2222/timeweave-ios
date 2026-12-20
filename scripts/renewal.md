# 时序每周无线续签

适用于当前 Mac 上已登录 Xcode 的个人团队、已配对的 iPhone 及其现有时序安装。使用 macOS 自带的 launchd 和 Xcode 的 Python 3、devicectl。Mac 应使用上海时区，周六 14:00 保持登录、联网、唤醒，手机开启开发者模式并与 Mac 在同一个可互访的 Wi-Fi 下。手机锁定时可能需要解锁。

## 安装

在仓库根目录指定曾经成功安装的 Release 包、对应的 devicectl 安装 JSON 回执、设备 UDID 和该构建的准确 Git 提交。不要用工作目录的未提交改动制作基准包。回执来自首次安装时的 `xcrun devicectl device install app --device "$UDID" "$APP" --json-output "$RECEIPT"`。已有回执无需重装。

```sh
base="$HOME/Library/Application Support/TimeWeaveRenewal"
plist="$HOME/Library/LaunchAgents/com.timeweave.weekly-renewal.plist"
/usr/bin/python3 -I scripts/renewal.py setup --app "$APP" --receipt "$RECEIPT" --device "$UDID" --revision "$COMMIT"
/usr/bin/python3 -I "$base/renewal.py" check
```

确认 check 成功后再加载。演练会向 Apple 请求新签名、构建、验证签名并备份手机数据，不会安装。首次初始化将最近一次已经过去的周六视为完成，首次自动续签在下一个周六。初始化时请确保手机上的签名有效期覆盖首次执行时间。

```sh
plutil -lint "$plist"
launchctl bootstrap "gui/$(id -u)" "$plist"
launchctl print "gui/$(id -u)/com.timeweave.weekly-renewal"
```

## 运行规则

- 周六 14:00 尝试一次。仅在尚未成功时，周六 20:00、周日 10:00 补试。登录时检查是否错过任务。当周已成功会直接退出，不连接手机。Mac 关机时无法执行。免费签名仅 7 天，续签可能短暂晚于到期时间。
- 固定源码快照、开发团队、版本号、构建号、设备及安装路径。Xcode 构建期间暂存这个团队、设备及 App 的个人描述文件以申请新签名，完成后还原。不撤销证书。新包必须签名有效、身份一致、过期时间延长且剩余超过 5 天。
- 安装前从时序容器复制整个 `Library/Application Support/TimeWeave`。核对文件清单、大小、更新时间和 JSON 结构。备份在用户私有目录下，含明文时间记录、账户缓存和导入归档，不含钥匙串凭据。成功后保留最近 4 份。续签期间请暂缓编辑。
- 只做原位覆盖，不卸载、不主动启动。安装后核对回执并重新下载数据逐文件比对 SHA-256。若安装结果不明或数据变化，保留 `pending.json` 并暂停后续安装。核对回执、手机版本及备份后再人工处理，不要盲目清除此标记或覆盖手机数据。
- Mac 通过系统通知报告结果，需允许脚本编辑器通知。另设的聊天提醒与本机任务相互独立。

## 排查与停用

`$base` 中的 `status.json` 保存最近一次正式执行结果，`check.json` 保存演练结果，`build.log` 保存最近构建日志，`backups` 保存备份。任务未完成时可通过 `launchctl kickstart "gui/$(id -u)/com.timeweave.weekly-renewal"` 补试，不要在安装中强行终止。

更换版本或手机时先确认没有运行中的安装，再卸载任务并归档原目录，保留所有备份。仅停用时执行前两行即可。聊天提醒需另行停用。

```sh
launchctl bootout "gui/$(id -u)/com.timeweave.weekly-renewal"
mv "$plist" "$base/disabled.plist"
mv "$base" "$base-$(date +%Y%m%d-%H%M%S)"
```

新版本完成手动验证后，使用对应安装回执和提交重新初始化。运行 `/usr/bin/python3 -B scripts/test_renewal.py` 可离线测试，测试不连接手机。

# SMB 同步（HarmonyOS）

把鸿蒙设备上的一个目录，一键同步到单位 SMB 共享。桌面卡片点一下即可，不需要打开应用、不需要常驻后台。

> 目标设备：HarmonyOS 2in1（本项目在 HUAWEI MateBook Pro S / API 26 上验证）

---

## 功能

| 能力 | 说明 |
|---|---|
| 卡片一键同步 | 桌面卡片点「立即同步」，后台完成，卡片回显结果 |
| 内容哈希判变更 | 不依赖时间戳（远端 mtime 不可控），用 SHA-256 比对 |
| 增量同步 | 索引记录 size + 本地 mtime + hash，未变更文件不读盘不上传 |
| 省电早退 | 全部未变更时**完全不建立 SMB 连接** |
| 崩溃恢复 | 写前日志 + 启动时收敛残留临时文件 |
| 目录授权持久化 | `persistPermission`，重启后仍可访问 |

## 使用方式

### 卡片（推荐）

1. 先把应用打开一次，选好本地目录、填好服务器/共享/账号，点「开始同步」跑通一次
2. 在桌面添加「SMB同步」卡片
3. 以后点卡片上的「立即同步」即可，卡片会显示 `20:05 已是最新` / `已上传 N 个` / `失败 N 个`

### 界面

打开应用后手动点「开始同步」，可看完整日志与进度。同时支持「开始监听」做前台实时同步（窗口最小化仍有效，关闭窗口则退出）。

---

## 构建

### 环境

| 项 | 版本 |
|---|---|
| DevEco Studio | 26.0.1（Release） |
| SDK | HarmonyOS 26.0.1 / API 26 |
| Node（DevEco 自带） | 24.x |

### 命令行构建

```powershell
$env:JAVA_HOME = 'D:\DevEco Studio\jbr'
$env:DEVECO_SDK_HOME = 'D:\DevEco Studio\sdk'
$env:PATH = "D:\DevEco Studio\tools\node;$env:PATH"

hvigorw --mode module -p product=default -p buildMode=debug assembleHap --no-daemon
```

产物：`entry/build/default/outputs/default/entry-default-signed.hap`

> 未配置签名时会产出 `-unsigned.hap`，无法安装。

### 签名

1. DevEco 打开工程 → `File > Project Structure > Project > Signing Configs`
2. 勾选 **Automatically generate signature** → 登录华为账号 → OK
3. 签名材料会生成在 `C:\Users\<你>\.ohos\config\`，
   配置写入工程根目录 **`.sign/sign-config.json5`**（不是 `build-profile.json5`）

**`.sign/` 已加入 `.gitignore`，含证书路径与加密口令，切勿提交。**

### 安装

```powershell
hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
```

---

## 架构

```
卡片点击（postCardAction: call + method）
        ↓
EntryAbility 后台拉起（不打开界面）
        ↓
HeadlessSync  ── 无 UI 执行，只写 hilog 与卡片状态
        ├─ Settings      读取参数（preferences）
        ├─ LocalSource   只读本地目录（URI→路径）
        ├─ IndexStore    索引（JSON，沙箱内）
        ├─ OpsJournal    写前日志
        ├─ SyncEngine    扫描 → 去抖 → 哈希 → 上传
        └─ RemoteSink    只写 SMB
        ↓
FormBridge.publishStatus → formProvider.updateForm → 卡片刷新
```

**同步目录对本程序只读**：所有临时文件、索引、日志都在应用沙箱，
避免把写操作回灌到被监听目录造成同步回环。

---

## 关键设计决策与依据

| 决策 | 依据（实测） |
|---|---|
| 用内容哈希而非 mtime | 客户端无法指定 mtime（HAR 无该参数）；服务器时钟稳定慢 4.24 s |
| 写入序列「临时文件 → 删目标 → 改名」 | 远端 `rename` 不能覆盖已存在目标（稳定复现） |
| 按目录批量列举 | 每次调用固定开销 100–170 ms，调用次数 = 目录数而非文件数 |
| 建目录结果持久化 | 早期每轮重建 22 个目录耗时 24 s |
| 空闲超时 10 s | 对齐 FreeFileSync RealTimeSync 的默认 `Delay` |
| 全部未变更不连 SMB | 建连是整套流程里最耗电的动作 |

---

## 已知限制

| 限制 | 影响 | 备注 |
|---|---|---|
| 单文件 ≤ 1 GiB | 超限无法同步 | HAR 的 `readFile`/`writeFile` 无 offset 参数，不可分块 |
| 整文件读入内存 | 大文件内存峰值 ≈ 文件大小 | 传输并发固定为 1 |
| 无断点续传 | 中断需整文件重传 | 同上 |
| 关闭窗口即退出 | 后台不再同步 | 设计取舍，用卡片按需触发替代常驻 |
| 不传播删除 | SMB 端只增改不删 | 防止误删共享盘文件 |
| 同名不同内容直接覆盖 | 与同步盘保持一致 | 可配置「远端目录」隔离 |

---

## 开发笔记（踩过的坑）

1. **`fs.listFile` 不接受 URI**：要先把 `file://docs/...` 去掉前缀得到裸路径。
2. **URI 里的中文是百分号编码**：必须 `decodeURIComponent`，纯 ASCII 目录测不出来。
3. **`listFile(recursion:true)` 只返回文件不返回目录**：空目录会消失。
4. **`compatibleSdkVersion` 不接受 `26.0.1(26)`**：新版 hvigor 只收纯版本号。
5. **签名配置在 `.sign/sign-config.json5`**，且 `build-profile.json5` 的 product 里要有 `signingConfig` 引用才会生效。
6. **长时任务需要同时声明权限与 `backgroundModes`**，缺一则报 `bgMode is invalid`。
7. **卡片 `call` 动作的 `params.method` 是必填**，漏了会被系统静默丢弃（不报错）。
8. **卡片的 `params` 会被序列化成 JSON 字符串**塞在 `want.parameters.params` 里，需二次解析。
9. **`JSON.parse` 在 ArkTS 中返回 `any` 会编译失败**，必须显式 `as` 断言。

---

## 目录结构

```
entry/src/main/ets/
├─ entryability/EntryAbility.ets   卡片触发入口（call → 无界面同步）
├─ pages/Sync.ets                   配置与手动同步界面
├─ pages/Index.ets                  SMB 能力探测页（T1–T6，诊断用）
├─ syncform/                        服务卡片
│  ├─ SyncFormAbility.ets
│  └─ pages/SyncCard.ets
└─ sync/
   ├─ Types.ets / LocalSource.ets / RemoteSink.ets
   ├─ IndexStore.ets / OpsJournal.ets / Engine.ets
   ├─ Hash.ets / Settings.ets / FormBridge.ets
   ├─ HeadlessSync.ets / BackgroundKeeper.ets / WatchManager.ets
   └─
```

`docs/` 下有 SMB 能力探测报告与同步方案设计文档。

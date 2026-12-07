<div align="center">

# Beat计薪

**打工人的实时工资计算器：每一分钟，都看得见值多少钱**

HarmonyOS 原生 App · 离线优先 · 多设备同步

![HarmonyOS](https://img.shields.io/badge/HarmonyOS-ArkTS-000000?logo=huawei&logoColor=white) ![ArkUI](https://img.shields.io/badge/UI-ArkUI-1F2329) ![API](https://img.shields.io/badge/HarmonyOS%20API-6.1.0(23)-4169E1) ![License](https://img.shields.io/badge/License-Apache%202.0-9C27B0)

<p align="center">
  <img src="https://vaedu-obs.obs.cn-south-1.myhuaweicloud.com/timer.jpg" width="22%" />
  <img src="https://vaedu-obs.obs.cn-south-1.myhuaweicloud.com/profile.jpg" width="22%" />
  <img src="https://vaedu-obs.obs.cn-south-1.myhuaweicloud.com/tools.jpg" width="22%" />
</p>

</div>

## 它能做什么

- **实时计时算薪**：开始上班就开始计时，收入随时间实时增长；支持暂停、继续、结束，结束后自动生成工时记录
- **离线也能用**：没有网络时可先在本地开始计时，联网后自动上报；如果账号在另一台设备上已有进行中的计时，会让你选择保留哪个、合并进记录，或取消
- **工时与收入管理**：工时记录、目标、排班、工资台账、通知
- **工具箱**：加班工资、月薪反推时薪、工作日统计、工作性价比、到手工资
- **游客模式与数据迁移**：先不登录直接用，之后登录可把本地数据迁移到账号
- **云同步**：华为账号登录，多设备数据同步；云同步需要你单独同意，随时可撤回并清除云端数据

## 整体架构

```mermaid
flowchart LR
    App["Beat计薪 App<br/>HarmonyOS / ArkTS"] -->|HTTPS| Nginx
    Nginx --> API["Spring Boot 后端<br/>/api/v1"]
    API --> DB[("MySQL")]
    API -->|授权码换 UnionID| Huawei["华为账号服务"]
    Job["定时任务<br/>注销清理 / 同步清理"] --> DB
```

App 内部分层：

```mermaid
flowchart LR
    Pages["pages 页面层<br/>五 Tab + Sheet"] --> Service["service 业务层<br/>计薪/同步/计时互斥/提醒/迁移"]
    Service --> Store["data 数据仓库<br/>RDB beat_salary.db + 同步队列"]
    Service --> Api["api 接口层<br/>BeatHttp + 认证/同步/计时 API"]
    Api --> Token["Asset Store Kit<br/>Token 密文存储"]
```

## 技术亮点

> 一个“离线优先 + 多设备”的 App，难点不在页面数量，而在弱网与冲突下的数据一致性。下面是客户端里最值得一看的几处设计。

**1. 离线优先，本地即真相**
所有数据先写本地关系型数据库 `beat_salary.db`（work_record / schedule / goal / payroll / notification / kv 等表），无网时全功能可用。云同步只是架在本地库之上的增量队列：变更入队即持久化（sync_queue 表），联网后按序补报，断点续传。

**2. 幂等与退避**
每个变更入队时生成持久化的 `changeId`，网络重试沿用同一 ID 与 `requestId`；指数退避，超过上限转失败等手动“重试失败项”；数据校验类错误（10001/50004/50005）不自动重试，避免死循环。

**3. 计时跨设备互斥的端侧处理**
每次计时操作生成一个 `Idempotency-Key` 并随队列持久化，重试复用；`occurredAt` 记录操作真实发生时间而非请求时间。他端占用互斥（`50001`）时弹三选项冲突流交由用户决定；会话状态不一致（`50002`）先做会话核对再决定刷新或放弃；会话被远端结束/取消统一走 `handleRemoteEnded` 流程——绝不降级保存记录、绝不误 Push。

**4. 冲突不丢数据**
Push 冲突（`CONFLICT`）时用服务端 payload 在本地落地冲突副本（`conflictOf` 标记），交给用户处理；被撤销的删除（`SERVER_KEPT`）也能恢复本地数据。首次开启云同步自动执行一次全量补录（本地全部记录与设置入队上传）。

**5. Token 不落明文**
accessToken / refreshToken / deviceId 全部走系统关键资产存储（Asset Store Kit，密文），Preferences 与数据库中不出现任何令牌，满足“Token 不得明文存储”的安全要求。

**6. 计薪引擎**
法定模式：节假日 3x / 周末 2x / 加班 1.5x；自定义模式三档费率支持 `37.5`（直接单价）或 `1.5X`（基础时薪×倍数）两种写法；每日加班阈值（默认 8h）内按正常时段计价。节假日数据打包在 rawfile（holidays.json），离线可用。

**7. 深浅色与沉浸式**
运行期深色切换的唯一驱动是 `EntryAbility.onConfigurationUpdate` 预写的配置值——真机日志证实 mediaquery 的 `change` 回调会返回滞后旧值，不可订阅。液态玻璃浮动底部导航 + 安全区适配，状态栏/导航条透明并随主题切换内容色。

## 关于本仓库

本仓库是 Beat计薪 的 **HarmonyOS 客户端**：一个 ArkTS / ArkUI 原生应用，离线优先，通过 HTTPS 调用后端 `/api/v1` 接口（后端为独立部署的 Spring Boot 服务）。

| 模块 | 说明 |
|---|---|
| 实时计时 | 计时中实时算薪；暂停 / 继续 / 分段；结束自动生成工时记录；支持手动补录 |
| 跨设备互斥 | 同一账号同时只有一个进行中计时；离线先计时、联网自动补报；他端占用时三选项冲突流 |
| 日历与排班 | 节假日展示（离线数据）、排班表、工时记录编辑 / 复制 / 删除 |
| 统计与目标 | 收入统计图表、存钱目标进度与达成通知 |
| 工具箱 | 加班工资、月薪反推时薪、工作日统计、工作性价比、到手工资 5 个计算器 |
| 账号与同步 | 华为账号登录（授权码）、游客模式、本地数据迁移上云、云同步开关与隐私同意 |

主入口 `Index`：五个懒加载 Tab（计时 / 日历 / 统计 / 工具 / 我的）+ 顶部通知中心 + 新手引导 + 欢迎页；其余功能以半模态 Sheet 呈现（账号、设置、隐私政策、工具管理等）。

### 技术栈

ArkTS · ArkUI（Tabs / Sheet / 液态玻璃） · RelationalStore（RDB） · Asset Store Kit（Token 密文存储） · 后台代理提醒（AgentReminder） · 华为账号服务（UnionID） · DevEco Studio

**权限**：`INTERNET` · `VIBRATE` · `PUBLISH_AGENT_REMINDER`

### 快速开始

**环境要求**：DevEco Studio（HarmonyOS API 6.1.0(23)+）、真机或模拟器

```bash
# 1. 用 DevEco Studio 打开项目根目录，等待 hvigor Sync 完成
# 2. File > Project Structure > Signing Configs，勾选 Automatically generate signature
# 3. 选择已连接的设备，Run 'entry'
```

联调后端：修改 `entry/src/main/ets/api/BeatApiConfig.ets` 的 `ENV`（`LOCAL` / `REMOTE` / `PROD` 三环境，`/api/v1` 前缀由 BeatHttp 统一拼接；注意真机上 `localhost` 指设备自身，需改电脑局域网 IP）。

### 配置

| 配置项 | 位置 | 说明 |
|---|---|---|
| `ENV` | `entry/src/main/ets/api/BeatApiConfig.ets` | 后端环境切换：LOCAL（localhost:8080）/ REMOTE / PROD |
| `client_id` | `entry/src/main/module.json5` metadata | AGC 应用 Client ID，需与华为账号服务凭据一致 |
| 签名材料 | `config/`（已 gitignore） | 本地签名证书与 profile，不入库 |

### 目录结构

```
entry/src/main/ets/
├── api/                  接口层：BeatHttp（统一前缀/错误码）、认证/数据/同步/计时/迁移 API、Token 安全存储
├── data/                 数据仓库：RDB（beat_salary.db）持久化 + 内存状态 + 同步队列
├── model/                领域模型（工时记录、目标、排班、台账、通知、计时状态等）
├── pages/                页面：Index 主入口 + 五 Tab（计时/日历/统计/工具/我的）+ 各功能 Sheet
├── service/              业务服务：计薪引擎、云同步 Push/Pull、计时互斥、节假日、提醒、迁移
├── utils/                工具：格式化、主题、同步映射、同步错误
├── entryability/         Ability 生命周期、系统深浅色配置监听
└── entrybackupability/   设备备份扩展
resources/rawfile/holidays.json    节假日数据（离线可用）
```

## 开发约定

给后续改代码的人：以下约定是实现里反复踩过的坑，改动相关逻辑前请先读一遍。

1. **跨组件刷新**：不层层传递回调，统一 `AppStorage('beatVersion')` 版本号 + 页面 `@StorageLink @Watch` 驱动刷新；改动共享数据后调用 `bumpVersion()`。
2. **金额与时长**：金额以“元”计算与展示；同步载荷中的时长一律毫秒（`durationMs`），入队前校正为各分段之和。
3. **Token 安全**：令牌只走 Asset Store Kit；严禁写入 Preferences、RDB 或日志。
4. **云同步门槛**：仅“已登录且已同意云同步”才调用业务同步接口；收到 `20009` 停止同步并引导用户开启，不得静默重试。
5. **计时幂等**：每个计时操作一个 `Idempotency-Key`，网络重试必须复用同一 Key；本地先记 `occurredAt`（操作真实发生时间，非请求时间）。
6. **深色模式**：运行期只信 `EntryAbility.onConfigurationUpdate` 预写的 `beatSysDark`；不要订阅 mediaquery 的 `change`（真机验证其返回滞后旧值）。
7. **游客数据**：不自动上传；迁移必须用户显式发起，分批上传校验后一次性提交。

## 开发状态

- 五 Tab 主框架与全部页面（计时 / 日历 / 统计 / 工具箱 / 我的）已实现。
- 华为账号登录、云同步 Push / Pull、计时跨设备互斥、游客数据迁移已实现。
- 已在真机（Mate 80 / HarmonyOS 6）验证核心链路。

## 许可证

[Apache License 2.0](LICENSE)

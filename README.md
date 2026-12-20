# StrivingCat · HoloCubic 版

适用于 **ClocTeck HoloCubic**（ESP32-S3 / 320×240 / Lua + LVGL 8.3），推荐固件 1.221。

## 效果预览

> 按实机布局合成的 320×240 画面（背景 + 猫精灵 + 道具）。

| 🚶 散步 | 🎣 钓鱼 |
| --- | --- |
| 🐭 捉老鼠 | 📖 奋斗专注 |

6 套造型与道具精灵

## 功能

- 6 套造型：原味 / 艺术家 / 酷猫 / 科学家 / 宇航员 / 学生猫
- 4 个场景：
  - **散步**：随机走动、打瞌睡、跳跃、说话
  - **钓鱼**：小猫坐岸边，单击飞来蝴蝶/蜻蜓并去追，追完自动回岸；双击钓起小鱼
  - **捉老鼠**：抛出老鼠，小猫追捕
  - **奋斗**：绑努力绑带，课桌前学习；15/30/45/60 分钟专注倒计时，结束响铃
- 音效：I2S 实时合成 PCM，无音频文件，跟随系统统一音量
- 界面跟随设备语言，支持简体中文、繁體中文、English、日本語、Deutsch，其他语言回退英文。更改系统语言后请重开应用。
- **浏览器管理页面**：参考官方 `CyberAquarium` 的 WebUI 模式，同一个 Wi-Fi 下用浏览器即可管理小猫（切换场景/造型、倒计时、偏好设置、触发互动），与设备按键双向实时同步

## 安装

1. 小电视连上 Wi-Fi，记下屏幕显示的 IP，例如 `192.168.1.42`。
2. 浏览器打开 `http://<设备IP>/devtools/`，用文件管理把仓库根目录下列出的运行文件和子目录上传到 `/sd/apps/StrivingCat/`。
   也可以用固件文件接口：`PUT /api/system/fs/upload?path=/sd/apps/StrivingCat/...`。
3. 在 Launcher 里短按 **DOWN** 重扫应用（或调用 `app.rescan()` / 重启设备）。
4. 打开 **StrivingCat** 即可。

上传后设备上的目录结构应为：

```text
/sd/apps/StrivingCat/
├── app.info
├── main.lua
├── locale.lua             ← 系统语言与界面翻译
├── main.png
├── info.html             ← 应用信息页（说明 + 7 张内嵌预览图）
├── control.html          ← 浏览器管理页面
├── web.lua               ← WebUI 后端（httpd 路由 + 配置持久化）
├── img/                  ← 43 张 BMP565 资源（约 1.3MB）
│   ├── bg_{walk,fish,mouse,study}.bmp
│   │                            4 张全屏背景（地形/HUD 带已烘焙）
│   ├── {idle,walk,sleep,study,jump}_{r,l}{0..N}.bmp
│   │                            双向共 28 张姿态帧
│   ├── outfit_2..6.bmp           5 套服装 overlay
│   ├── band.bmp                  场景 4 奋斗绑带（白字「奋斗」）
│   ├── prop_{butterfly,dragonfly,fish,mouse,pen}.bmp
│   │                            5 张动态道具精灵（阶段 3）
│   └── assets.lua                资源清单（阶段 3 生成）
└── font/
    ├── cat_{zh-CN,zh-TW,ja,de}.bin
    └── OFL-NotoSansCJK.txt
```

## 浏览器管理页面

打开应用后，在同一 Wi-Fi 下用浏览器访问：

```text
http://<设备IP><route_base>/
```

其中 `<route_base>` 是固件给应用分配的路由前缀（通常是 `/StrivingCat` 之类，以 `app.route_base()` 返回值为准）。直接访问根路径会返回管理页面。

页面可以做：

- **实时状态**：场景、造型、动作、位置 X、倒计时、帧率，每 1.5 秒自动刷新
- **场景 / 造型**：按钮一键切换，与设备按键同步
- **互动操作**：互动、钓一条鱼、放老鼠、打气、跳一下、说句话（需对应场景时会自动切过去）
- **专注倒计时**：15/30/45/60 分钟时长、开始、暂停/继续、重置
- **偏好设置**：音效、自动散步、气泡台词、敲击感应开关，保存到设备
- **敲击灵敏度**：灵敏 / 标准 / 保守三档，点一下即保存生效，无需改代码重新部署

后端实现（参考 `CyberAquarium/package/web.lua`）：

- `app.route_base()` + `httpd` 注册 `/`、`/state`、`/settings`、`/action` 四个路由
- 配置用 `settings.0.json` / `settings.1.json` **双槽位**交替写，中断写入时上一份完好
- `token` 防跨会话误提交、`revision` 防多页面互相覆盖（冲突返回 409，页面自动刷新）
- WebUI 启动失败会静默降级，不影响本机动画与按键；退出应用时自动注销路由并关闭 httpd

## 敲动交互（物理敲击）

设备端用 IMU 加速度识别**物理敲击**（敲机身），算法参考官方 `CyberAquarium` 的摇一摇检测：`imu.raw()` 六轴加速度转 g，用相邻采样差分 `delta` 抓冲击、`force` 模长排除缓慢倾斜。

与官方不同的是：官方用**双脉冲**（0.36s 内两次冲击）识别「摇一摇」，而我们需要离散的「敲一下 / 连敲两下」。双脉冲要求一次敲击凑齐两次冲击（轻敲凑不齐 → 必须狠敲），且把间隔拖长、与连击冲突，因此这里改成 **单脉冲 + 短冷却去抖**：一次冲击即一次敲击，0.22s 冷却盖住单次敲击的余振，双击窗口 600ms。冷却必须小于双击窗口，否则第二下敲击会被挡在窗口外、连击永远不生效。

**灵敏度可在管理页实时切换**（点档位即保存生效，无需改代码）：

| 档位 | delta 阈值 | force 偏离 1g | 适用 |
| --- | --- | --- | --- |
| 灵敏（默认） | 0.10g | 0.06 | 轻敲即可，推荐先用这档 |
| 标准 | 0.16g | 0.08 | 平衡 |
| 保守 | 0.22g | 0.12 | 环境晃动多、防误触 |

参数集中在 `main.lua` 顶部 `KNOCK_LEVELS` / `KNOCK_COOLDOWN` / `DOUBLE_MS`。

> **重要**：必须注册 `app.on("imu", ...)` 才会激活 IMU 事件源——官方 `CyberAquarium` 也是这么做的。只轮询 `imu.raw()` 而不注册事件，`seq` 会长期不变，敲击永远不触发。这一条是「敲击没反应」的头号原因。

敲一下 / 连敲两下按场景分发（与按键完全一致）：

| 场景 | 敲一下 | 连敲两下 |
| --- | --- | --- |
| 🚶 散步 | 切换衣橱（换装） | 换一套造型 |
| 🎣 钓鱼 | 飞来蝴蝶或蜻蜓，小猫去追 | 钓起一条小鱼 |
| 🐭 捉鼠 | 抛出一只老鼠，小猫去追 | 同单敲 |
| 📖 奋斗 | 切换 15/30/45/60 分钟 | 开始 / 暂停 / 继续倒计时 |

> **敲不灵敏？** 管理页切到「灵敏」；仍不行就调低 `KNOCK_LEVELS` 的 delta 阈值。**误触发？** 切「保守」或调大冷却 `KNOCK_COOLDOWN`。SDK 无原生敲击 API，这是纯软件识别，需要实机微调。

### 敲击没反应怎么排查

诊断默认关闭。将 `KNOCK_DIAG` 设为 true 并重开应用后，应用会在应用目录写 `knock-log.txt`（每轮启动重置），照下面的顺序看：

| 日志内容 | 说明 / 处理 |
| --- | --- |
| 文件不存在或只有 `diag start` | 应用没跑起来，看同目录 `last-error.txt` 的运行错误 |
| `imu.raw unavailable` 心跳 | 固件较旧，无 `imu.raw`；此时只能用按键 |
| `app.on(imu) event alive` 缺失 | IMU 事件源未激活，检查 `app.on("imu", ...)` 注册 |
| 有心跳但 `samples=0` | `seq` 不变，IMU 没有新采样（事件源或采样任务未启动） |
| `samples` 增长但没有 `impulse` | 冲击太弱，管理页切「灵敏」或调低 `KNOCK_LEVELS` 阈值 |
| 有 `impulse`、无 `KNOCK confirmed` | 冲击落在冷却内（余振被合并），属正常；若每下敲击都无确认，调小 `KNOCK_COOLDOWN` |
| 有两条 `KNOCK confirmed` 但没触发双击动作 | 冷却 ≥ 双击窗口，调小 `KNOCK_COOLDOWN` 或调大 `DOUBLE_MS` |
| `KNOCK confirmed` 但画面没变化 | 检测已通，问题在动作分发；确认管理页「敲击感应」是勾选状态 |

`impulse` 行会打出实际 `delta`、`force` 和当前阈值 `th`，可以直接据此选档位。排查完把 `KNOCK_DIAG` 设为 `false` 关掉日志写入。

其他按键（备用，敲击是主交互）：

| 按键 | 作用 |
| --- | --- |
| 左 / 右（短按） | 切换场景 |
| 下（短按） | 切换造型 |
| 上（短按） | 按场景互动（换装 / 出虫 / 放老鼠 / 切时长） |
| 上（双击） | 钓鱼：钓小鱼；奋斗：开始/暂停 |
| 上（长按） | 奋斗场景重置计时。运行、暂停时单敲不会更改时长 |
| 机身 HOME（短按） | 退出 |
| HID Pad 手柄 SELECT / HOME | 退出。使用 ble-main 标准映射 |

管理页 `control.html` 通过 Wi-Fi 控制，两边状态实时同步。

## 实现说明

- 入口 `main.lua`，用 `tmr` 以 20fps 驱动，LVGL Canvas 逐帧绘制（官方示例 `ConwayLife`、`Spectrum` 同类做法）。
- 对 `lv_canvas_draw_rect` / `lv_canvas_draw_line` 做了 dsc 与简写两种签名探测，兼容不同固件绑定。
- 所有定时器、按键监听、I2S、字体句柄在退出时释放，符合官方 App 生命周期要求。
- 音效首次互动时才初始化 I2S（GPIO 48），失败会静默降级，不影响动画。

## 字体

12px 字库由 [Noto Sans CJK Medium](https://github.com/notofonts/noto-cjk/tree/main/Sans/OTF) 的 SC、TC、JP 字体生成，遵循 font/OFL-NotoSansCJK.txt。英文和德文共用带 ASCII 的 cat_de.bin。增补翻译时请同步更新字库。使用 lv_font_conv，参数为 --size 12 --bpp 2 --format bin --no-kerning -r 0x20-0x7E，另用 --symbols 添加 locale.lua 中对应语言的非 ASCII 字符。

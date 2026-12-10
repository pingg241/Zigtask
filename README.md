# Zigtask

用 Zig 编写的便携式 Windows x64 任务管理器。提供原生 Win32 进程列表与性能页。每秒采样一次，直接启动 Zigtask.exe 即可，无需管理员权限。发布包也不需要安装额外的 C 运行库。

| 操作 | 使用方式 |
| --- | --- |
| 查找进程 | Ctrl+F，输入名称的一部分或完整 PID。Esc 清空。 |
| 调整视图 | 单击表头排序，再次单击反转。拖动列边界调整宽度，拖动表头调整顺序。 |
| 查看详情 | 选择一行后按 Enter、双击或按 Details。显示采样到的父 PID、线程数和重新验证身份后的映像路径。 |
| 性能页 | Ctrl+2 切换性能页，查看最近 60 个样本的 CPU、物理内存、全机磁盘读写和物理网卡收发，以及逻辑处理器数量与开机时长；Ctrl+1 返回进程。 |
| 设备 | Ctrl+3 查看每块物理磁盘读写、每张活跃物理网卡收发的实时速率。 |
| 刷新与导航 | F5 请求采样。Tab 切换控件，方向键在表中移动。 |

CPU 表示进程占整机处理器时间的比例。首个样本、权限受限或进程身份变化时不显示 CPU 用量。多处理器组机器使用所有处理器的运行时间归一化进程占比；整机曲线读取 Windows 的全组性能计数器。工作集是当前驻留物理内存，单位为 MiB。短命进程可能在两次采样之间退出，父 PID 也是快照值。超过 16,384 行时进程计数用加号标出截断。

## 下载、构建与验证

正式版本见 [Releases](https://github.com/pingg241/Zigtask/releases)（ZIP 和 SHA-256 校验文件）。预览构建：打开 [Windows milestone](https://github.com/pingg241/Zigtask/actions/workflows/windows.yml)，从目标提交的成功运行下载带该 SHA 的 Zigtask-windows-x64 压缩包并解压。GitHub 下载 Actions 构件可能要求登录。

使用 [Zig 0.17.1](https://ziglang.org/download/)，在仓库根目录执行：

```powershell
zig build -Doptimize=ReleaseSmall
.\zig-out\bin\Zigtask.exe
```

里程碑完成后统一运行 `./ci/suite.ps1 model`、`./ci/suite.ps1 view`、`./ci/suite.ps1 history` 及 `./ci/smoke.ps1`。各组按测试名称隔离执行并汇总失败。冒烟测试从实际 EXE 打开窗口，等待两次采样并检查自身的身份、CPU、工作集、路径、搜索、列表行数和性能页实际绘制，并检查磁盘速率及网卡枚举。标准 Windows Server runner 的结果和桌面 Windows 10/11 的人工验收单独记录。

更改 `VERSION` 时需添加对应的 `docs/releases/v版本号.md`。合并至 `main` 后，GitHub Actions 在所有独立 Windows 测试和压缩包内 EXE 的冒烟测试通过时自动检查并发布新版本。已发布版本不覆盖；PR 仅产出预览包，不发布。若发版中途留下草稿，检查草稿与资产后再重试，不得改动已有 tag。

## 实现

- `sample.zig` 以有限查询权限打开进程句柄，作用域结束时关闭。两个快照交替复用容量，根据 PID 查找上一条记录，再核对创建时间。工作线程完成后通知窗口；慢速采样时只保留一个请求。
- 性能页复用采样线程。磁盘为物理磁盘读写总量，网络为活跃物理以太网与 Wi-Fi 的收发合计，不含 VPN／隧道。绘图只读固定长度的 60 样本环形缓冲；零表示空闲，缺失或预热时留空。设备页显示逐盘和逐网卡的实时速率，暂不保留逐设备历史。GPU 有计数器时显示最忙引擎历史及系统专用／共享 GPU 内存用量，不可用时留空；尚未与实体 GPU 负载对照。
- `model.zig` 处理计数器和身份，`view.zig` 处理排序、缺失值和 PID 搜索。两者均可脱离 Windows 测试。
- `main.zig` 使用 Windows 的虚拟列表。筛选和排序操作移动 16 位行索引，文本按可见单元格生成。进程行保留 UTF-16 名称，刷新时不逐行分配字符串。图片路径仅在打开详情时读取。

[兼容性、功能路线图与性能验收](docs/ROADMAP.md)

# 两路 ADC 时间戳校时接入与合流（`adc_time_merge`）

面向“低 12 位时间戳回绕 + 独立轮次标识 + 进度报告”的双通道 ADC 采样系统，交付：

- **可综合 RTL**（Verilog-2001 风格，无锁存器）：每路 64 项缓存、进度水印、旧轮迟到分流、按完整时间整数排序的双通道合流（同刻 A 先）、独立迟到报告通道、满缓冲背压。
- **自检 Testbench**：从完整时间整数生成 `tag = t[11:0]`、`round = t >> 12`，覆盖 4095→0 整圈回绕、新轮注入整轮以前的同低位样本、正常同刻 A/B 配对、慢路空闲且进度已确认、同拍正常+迟到传输、>32 条标记迟到单列、80/70 项超预算背压。
- **Windows 仿真/综合命令与脚本**（Icarus Verilog、Yosys，另附 Vivado / ModelSim 入口）。

本仓库在交付环境中已用本机 **Icarus Verilog 11.0** 完成编译与仿真（`-g2012 -Wall` 与 `-g2005` 均零警告通过，740 项检查 0 错误），并用本机 **Yosys 0.23** 完成通用综合（网表中无任何 `$_LATCH` 单元）。Windows 批处理/PowerShell/Vivado/ModelSim 脚本因本环境为 Linux 容器、无对应工具而**未在 Windows 上实跑**，但其封装的核心命令与已验证命令完全一致（见文末“验证与未验证项”）。

---

## 1. 需求与实现对照

| 需求（题面） | 实现位置 | 自检覆盖 |
|---|---|---|
| 低 12 位时间戳 4095→0 回绕，新旧样本可能同号 | `adc_channel.v` 用 `key={round,tag}` 重建可比较完整键 | P1：两路驱动 t=4090..4102，日志可见 `0xfff(round0)`→`0x01000(round1)` |
| 独立轮次标识 | 每通道独立 `a_round/b_round` 输入（参数 `ROUND_W=8`） | P1 注入 `round=0,tag=5` 的旧样本与 `round=1,tag=5` 新样本同号对照 |
| 进度报告证明该通道不再产生对应时刻以前的有效样本 | 每通道 `prog_*` 脉冲加载水印寄存器 `prog_key`，置 `prog_ok` | P1/P3/P4/P5/P6 多次推进；P3 先验证未确认时合流等待 |
| 旧轮同低位迟到样本须识别并单列 | 入口分类 `is_late = prog_ok && (key < prog_key)`，写入独立迟到 FIFO，经独立 `late_*` 输出 | P1 注入 1 条；P4 注入 35A+3B；逐条比对键/数据/通道/序号 |
| 超过 32 个标记的迟到样本须单列 | 每条迟到记录带每通道单调 `late_seq` 标记；`late_total[15:0]` 累计、`late_gt32`（`>32`）状态；迟到流始终逐条列出 | P4 后 `late_total=39`、`late_gt32=1`，38 条切片全部精确核对 |
| 按实际先后出队，同刻 A 路先 | `adc_time_merge.v` 仲裁：双队头比较 `a_key<=b_key` 归 A、`b_key<a_key` 归 B；等键 A 胜并置 `m_tie` | P1/P2 共 22 组同刻配对，顺序均为 A(tie=1)→B |
| 暂时无数据不代表该路结束；进度足够时另一侧可继续 | 合流无“结束”状态；仅当空队侧 `prog_ok && 队头key <= prog_key` 才放行另一侧 | P3：B 空闲且无进度时 A 的 3 条被扣留 12 周期以上且 `m_valid=0`；B 进度到 6010 后 A 的 10 条按序全部输出 |
| 进度报告只有对应通道确认后才能推进边界 | 水印仅在该通道 `p_valid` 被接收时更新并置 `prog_ok`；仲裁门控逐通道使用各自水印 | P3 门控前后对比；TB 检查 `b_prog_ok` |
| 旧轮迟到与新轮正常同拍出现，迟到不得消耗正常出队时隙 | 正常合流与迟到仲裁是两套独立 valid/ready/FIFO/pop 逻辑，无共享状态 | P1 构造同周期双输出传输，监视器计数 `out_both=1`（精确发生在 t=625000ps：N#0 A@4090 与 L#0 旧 key5 同拍）；另有同拍入口对 `ing_both=1` |
| 每路最多缓存 64 项 | 正常 FIFO `FIFO_AW=6`（深 64），指针带 wrap 位，`full` 准确 | P5 A 突发 80、P6 B 突发 70，输出停滞时占用精确到 64、`ready=0` 且 `valid` 保持，记录停滞周期 |
| 输入超预算必须背压，不能无提示丢正常样本 | `s_ready` 按当前分类选择对应 FIFO 的 `!full`；源保持 valid/数据；握手计数与最终 205 条精确比对 | P5/P6 释放后 80/70 条全部按序到达，计数与内容零误差；协议稳定性检查无报错 |
| 可综合、综合无锁存器 | 仅有时钟 always 与连续赋值；Yosys 综合网表仅含 DFF/组合单元，`$_LATCH` 计数为 0 | `build/yosys_synth.log`、`build/adc_time_merge_synth.v` |
| 完整时间整数生成标签与轮次 | TB 函数 `ftag(t)=t[11:0]`、`frnd(t)=t>>12`、`fkey(t)=t[19:0]` | 全部激励由整数时间生成 |

---

## 2. 目录结构

```
/workspace
├── rtl/
│   ├── adc_fifo.v            # 通用单时钟同步 FIFO（深 2^AW，默认 64；组合读队头）
│   ├── adc_channel.v         # 单通道入口：进度水印 + 迟到分类 + 正常/迟到双 FIFO + 背压
│   └── adc_time_merge.v      # 顶层：双通道例化 + 有序合流仲裁 + 迟到仲裁 + 累计计数
├── tb/
│   └── tb_adc_merge.v        # 自检 testbench（P1..P6 场景 + 双记分板 + 顺序不变量 + 协议检查）
├── sim/
│   ├── run_sim.bat           # Windows CMD 一键仿真（Icarus）
│   ├── run_sim.ps1           # Windows PowerShell 一键仿真
│   ├── run_sim.sh            # Linux/macOS 一键仿真（本环境已实跑）
│   └── modelsim_run.do       # ModelSim/Questa 批处理入口（未在本机验证）
├── synth/
│   ├── synth_yosys.ys        # Yosys 综合脚本（通用、工具无关）
│   ├── run_synth.bat         # Windows CMD 一键 Yosys 综合
│   ├── run_synth.sh          # Linux/macOS 一键 Yosys 综合（本环境已实跑）
│   └── vivado_synth.tcl      # Vivado 批处理综合（未在本机验证）
├── Makefile                  # make sim / make synth / make clean（可选）
├── build/                    # 生成物（仿真 vvp/VCD/日志、综合网表；已被 .gitignore）
└── README.md
```

---

## 3. 接口与关键语义

顶层模块：`adc_time_merge`（参数默认 `TAG_W=12, ROUND_W=8, DATA_W=16, FIFO_AW=6, LATE_AW=6, SEQ_W=16, LATE_THRESH=32`）。

| 端口 | 方向 | 含义 |
|---|---|---|
| `clk` / `rst_n` | in | 单时钟；异步低有效复位 |
| `a_valid/a_ready`、`a_tag[11:0]`、`a_round[7:0]`、`a_data[15:0]` | in/out | A 路采样入口，标准 valid/ready；`ready=0` 即背压，源须保持数据 |
| `a_prog_valid`、`a_prog_tag`、`a_prog_round`、`a_prog_ok` | in/out | A 路进度报告：`prog_valid` 一个周期脉冲载入水印；`prog_ok` 表示已收到过确认报告 |
| `b_*` | 同 A | B 路对应信号 |
| `m_valid/m_ready`、`m_tag`、`m_round`、`m_data`、`m_chan`、`m_tie` | out/in/out | 正常合流输出；`m_chan=0` 为 A、`1` 为 B；等刻 A 胜出周期 `m_tie=1` |
| `late_valid/late_ready`、`late_tag`、`late_round`、`late_data`、`late_seq`、`late_chan` | out/in/out | 独立迟到报告流；`late_seq` 为**每通道**从 1 递增的标记/序号，`late_chan` 区分通道 |
| `late_total[15:0]`、`late_gt32` | out | 两通道累计被接收的迟到样本数；`late_total > 32` 时 `late_gt32=1` |
| `a_count/b_count`、`a_late_count/b_late_count` | out | 各正常/迟到 FIFO 占用量（0..64） |

**键的定义**：`key = {round, tag}`（默认 20 位）。在本交付的激励约定下，两路的 `round` 都是同一 12 位自由计数时间的回绕次数（`full_time >> 12`），因此 `key` 就是跨回绕的单调完整时间；`round` 作为独立端口由各通道输入，硬件不假设两路同拍对齐。

**进度约定（含端点）**：进度报告边界 `P={prog_round,prog_tag}` 表示“该通道不再产生 `key < P` 的有效样本”。因此：

- 入口分类：报告已确认且新到样本 `key < P` → **迟到**，进迟到队列；其余进正常 64 项队列。报告到达前已在队列中的样本仍属正常，按序排出（不会被追溯改判）。
- 合流放行（以 A 队头 `ka` 为例）：
  - B 队头非空：直接比较 `ka <= kb` 则 A 出（等键 A 先）；
  - B 队列为空：仅当 `b_prog_ok=1` 且 `ka <= b_pkey` 时放行 A——B 的水印保证它之后不可能带来更早的样本；等键情形由 A 优先规则自然覆盖。
  - B 侧对称。

**迟到通道独立性**：迟到仲裁（A 队列优先、A 空才选 B）与正常合流仲裁各用各的 FIFO 读指针和握手，二者在同一时钟周期可同时完成传输；迟到流的 `late_ready` 不影响正常 `m_*`，反之亦然。

**背压与无丢失**：`s_ready` 是组合信号，等于“当前样本将进入的那个 FIFO 未满”。正常队列深 64；迟到队列同样深 64，迟到突发超过队列时同样通过 `s_ready=0` 反压源端。设计中没有任何丢弃路径。

**无锁存器**：所有时序只在 `posedge clk`（带异步复位）的 `always` 中更新；仲裁与输出全部为连续赋值且无未赋值分支。Yosys 综合后网表单元仅为 `$_DFF*` 与组合门。

---

## 4. 自检 Testbench 场景

`tb/tb_adc_merge.v` 为纯 Verilog-2001 风格（可用 `-g2001/-g2005/-g2012` 编译），内置：

- 时钟 10 ns、异步复位、全局看门狗；
- 两个独立被动监视器，分别捕获正常流与迟到流（数组记分板 + 周期计数 + payload 稳定性协议检查）；
- 每阶段独立期望数组，逐记录比对 `key/data/chan/tie/seq` 与切片计数；
- 全量顺序不变量审计：键单调不减；等键相邻必须 A→B；`m_tie` 只能出现在 A 记录；
- 事件计数：同拍入口握手 `ing_both`、同拍正常+迟到输出 `out_both`、背压停滞周期；
- 文本流水账 `build/sim_output_log.txt` 与 VCD 波形 `build/adc_merge_wave.vcd`。

| 阶段 | 激励 | 期望（已实测） |
|---|---|---|
| P1 | 两路 t=4090..4101 穿过 `4095→0`；A 进度=4102；同拍注入 A 旧轮 `{r0,tag5}`（data `0xA005`）与 B 新轮 t=4102 `{r1,tag6}` | 正常 25 条：4090..4101 每刻 A(tie)→B，再加 B@4102；迟到 1 条：A seq1 key=5 data=A005；`ing_both=1`、`out_both=1`（t=625000ps 同拍）；`late_total=1` |
| P2 | 两路 t=5000..5009 完全同刻配对，输出先停滞再统一放行；A 进度推进到 5010 以覆盖末条 B 单尾 | 20 条，每键 A(tie=1)→B；无迟到 |
| P3 | B 全程无数据；先不发 B 进度，发 A t=6000..6002 并观察 12 周期；随后 B 进度=6010，再发 A t=6003..6009 | 进度前正常计数零增长且 `m_valid=0`；进度后 10 条 A 按 6000..6009 输出，`b_prog_ok=1` |
| P4 | 停滞迟到消费端；A 进度=6200；注入 A 旧轮 key100..134 共 35 条（A seq2..36）、B 旧轮 key200..202 共 3 条（B seq1..3）；检查状态后放行 | 迟到 38 条顺序为 A 35 条（带序号）后 B 3 条；`late_total=39`、`late_gt32=1`、`a_late_count=35`、`b_late_count=3` |
| P5 | `m_ready=0`，A 以每周期 1 条速率突发 80 条 t=7000..7079；B 水印先置 7100 | 占用到 64 时 `a_ready=0`、`a_valid` 保持，停滞 ≥5 周期；放行后 80 条精确有序，终态 `a_count=0` |
| P6 | 对称：B 突发 70 条 t=7200..7269；A 水印置 7300 | B 同样在 64 处背压；70 条精确有序，`b_count=0` |

最终合计：正常输出 **205** 条（25+20+10+80+70）、迟到 **39** 条（1+35+3），`checks=740 errors=0`，打印 `RESULT: PASS`。

---

## 5. Windows 下仿真命令

### 方式 A：一键脚本（推荐）

安装 [Icarus Verilog for Windows](https://github.com/steveicarus/iverilog/releases)（安装时勾选把 `bin` 加入 PATH；提供 `iverilog.exe`、`vvp.exe`、可选 GTKWave），然后在仓库根目录任选：

```bat
:: CMD
sim\run_sim.bat
```

```powershell
# PowerShell（若遇到执行策略限制）
powershell -ExecutionPolicy Bypass -File .\sim\run_sim.ps1
# 或在已放开策略的会话中
.\sim\run_sim.ps1
```

脚本会创建 `build\`，编译、运行、回显完整日志，并以 `build\sim_console.txt` 中是否出现 `RESULT: PASS` 作为退出码（0 成功 / 2 自检失败 / 90 缺工具）。

### 方式 B：手动命令（CMD / PowerShell 通用）

```bat
mkdir build 2>nul
iverilog -g2012 -Wall -o build\sim.vvp ^
    rtl\adc_fifo.v rtl\adc_channel.v rtl\adc_time_merge.v ^
    tb\tb_adc_merge.v
vvp build\sim.vvp
```

PowerShell 中把行尾 `^` 换成反引号 `` ` ``，或写成一行：

```powershell
iverilog -g2012 -Wall -o build/sim.vvp rtl/adc_fifo.v rtl/adc_channel.v rtl/adc_time_merge.v tb/tb_adc_merge.v
vvp build/sim.vvp
```

### 波形与日志

```bat
gtkwave build\adc_merge_wave.vcd
```

- `build\adc_merge_wave.vcd`：全阶段波形（含 DUT 内部 FIFO 指针/水印/仲裁信号）。
- `build\sim_output_log.txt`：两个输出流的独立时间序文本记录。
- `build\sim_console.txt`：自检控制台全文。

VCD 时间单位为 1 ps，各阶段输出窗口（与日志首列/VCD `#time` 对应）：

| 阶段 | 时间窗 (ps) | 看点 |
|---|---|---|
| P1 回绕+旧轮迟到+同拍双传 | 625000–865000（激励从 0 开始） | `m_*` 走出 `...0xfff→0x01000...`；`#625000` 处 `m_handshake` 与 `late_handshake` 同时为 1；`late_*` 显示 key=00005 |
| P2 同刻配对 | 1325000–1515000 | 每键 `m_chan` 0(A,`m_tie=1`)  then 1(B) |
| P3 慢路空闲+进度 | 1745000–1885000（进度脉冲在其之前） | 进度前 `m_valid=0`；`b_prog_ok` 拉高后 A 流连续 |
| P4 >32 迟到单列 | 2705000–3075000 | `late_seq` 00002..00036（A）后 00001..00003（B）；`late_gt32` |
| P5 A 背压 | 3865000–4655000 | `a_count` 到 64、`a_ready=0` 期间 `a_valid` 保持；释放后恢复 |
| P6 B 背压 | 5445000–6135000 | 同上（B，70 项突发） |

### 方式 C：ModelSim / Questa（若本机已装）

```bat
vsim -c -do sim\modelsim_run.do
```

### Linux/macOS（本交付环境实测方式）

```bash
bash sim/run_sim.sh          # 等价于下面两条
# iverilog -g2012 -Wall -o build/sim.vvp rtl/adc_fifo.v rtl/adc_channel.v rtl/adc_time_merge.v tb/tb_adc_merge.v
# vvp build/sim.vvp
```

---

## 6. Windows 下综合命令

### Yosys（通用、免费，与本环境验证一致）

安装 [Yosys](https://yosyshq.net/yosys/) 并确保 `yosys.exe` 在 PATH：

```bat
synth\run_synth.bat
```

或手动：

```bat
mkdir build 2>nul
yosys synth\synth_yosys.ys
```

> 注意：不同 Yosys 版本的 `-c` 语义不同（本环境 0.23 中 `-c` 指 Tcl 脚本，`.ys` 命令脚本用位置参数或 `-s`），所以脚本统一使用 `yosys synth\synth_yosys.ys`。

产物：`build\adc_time_merge_synth.v`（门级网表）、`build\yosys_synth.log`。脚本会扫描网表，若出现 `$_LATCH` 单元则以退出码 3 失败。

本环境实测综合摘要（Yosys 0.23，`synth -top adc_time_merge`）：

```text
Number of cells: 35841
  $_DFFE_PP_  11264     # 4 个 64 深存储器的全部存储位
  $_DFFE_PN0P_   102    # 指针/计数器等带异步复位使能触发器
  $_DFFE_PN0N_    28
  $_DFF_PN0_      16
  （其余为 $_MUX_/$_AND_/$_OR_/... 组合单元）
```

网表中 `_LATCH` 匹配数为 **0**；Yosys `check` 通过，仅有“memory 被替换为寄存器列表”的通用流程提示（目标 FPGA 工具通常会把同样的数组推断为 RAM/BRAM 或分布式 RAM）。

### Xilinx Vivado（若已安装；本环境未安装，未实跑）

```bat
vivado -mode batch -source synth\vivado_synth.tcl
:: 可选指定器件：
vivado -mode batch -source synth\vivado_synth.tcl -tclargs xc7a100tcsg324-1
```

脚本自动建工程、加入 `rtl/*.v`、以 `adc_time_merge` 为顶层综合，并写出 `build\vivado\` 下的网表、利用率与时序报告。

### Intel Quartus / 其他工具

直接把 `rtl/adc_fifo.v、rtl/adc_channel.v、rtl/adc_time_merge.v` 加入工程，顶层设为 `adc_time_merge`；RTL 为 Verilog-2001 可综合子集，无仿真专用构造。

---

## 7. 本环境已执行的验证（事实记录）

- 工具：`iverilog` Icarus Verilog 11.0、`vvp` 11.0、`yosys` 0.23（Debian 源）、Python 3.11；未安装任何新工具，未使用 Docker/WSL 调用。
- 编译：
  - `iverilog -g2012 -Wall -o build/sim.vvp rtl/adc_fifo.v rtl/adc_channel.v rtl/adc_time_merge.v tb/tb_adc_merge.v` → 退出 0，无警告；
  - 额外 `-g2005` 严格模式同样编译通过。
- 仿真：`vvp build/sim.vvp` → `checks=740 errors=0`、`RESULT: PASS`；正常 205/205、迟到 39/39、同拍入口对 1、同拍输出对 1；VCD 与日志已生成。
- 脚本：`bash sim/run_sim.sh`（清空 `build/` 后）与 `bash synth/run_synth.sh` 均退出 0。
- 综合：`yosys synth/synth_yosys.ys` 退出 0，`check` 通过，网表无锁存单元。

## 8. 未验证 / 限制说明

- 本交付环境是 Linux 容器，没有 Windows、`cmd.exe`/PowerShell、Vivado、Quartus、ModelSim，因此 `sim\run_sim.bat`、`sim\run_sim.ps1`、`synth\run_synth.bat`、`synth\vivado_synth.tcl`、`sim\modelsim_run.do` 仅经过人工/语法层面检查，**未在 Windows 上实际执行**；它们调用的 `iverilog`/`vvp`/`yosys` 命令行已在同版本 Linux 工具链上验证。Windows 上若 Icarus/Yosys 版本较旧，建议使用第 5、6 节的手动命令（RTL 同时通过 `-g2005` 编译，兼容旧版工具）。
- 综合验证使用 Yosys 通用工艺映射（存储器展开为触发器）；未做特定 FPGA 器件的布局布线与时序收敛，也未做门级后仿。时序收敛需在目标器件工具中结合约束确认（设计为单时钟、无跨时钟域、无组合环路）。
- 轮次宽度默认 8 位（可参数化）；若实际系统轮次计数器位宽或回绕语义不同，改 `adc_time_merge` 的 `ROUND_W` 并让 TB 的 `frnd` 与之匹配即可（TB 默认从完整时间整数取 `t>>12`，测试时长内轮次仅到 2）。

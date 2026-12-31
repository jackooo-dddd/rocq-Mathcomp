# rocq-Mathcomp

把 Rocq 的数学库 **MathComp 2.6.0** 和 **MathComp Analysis 1.19.0** 翻译成 Lean 4。

本仓库包含翻译器、运行脚本和全部输入数据。共 12 个包、45,228 个声明，全部翻译成功，每条结果都由 Lean 内核检查。

## 翻译的内容

| 包 | 版本 | 声明数 |
|---|---|---|
| `boot` | MathComp 2.6.0 | 7,957 |
| `order` | MathComp 2.6.0 | 3,896 |
| `finite_group` | MathComp 2.6.0 | 2,470 |
| `algebra` | MathComp 2.6.0 | 14,378 |
| `solvable` | MathComp 2.6.0 | 1,981 |
| `field` | MathComp 2.6.0 | 3,612 |
| `classical` | MathComp Analysis 1.19.0 | 5,263 |
| `reals` | MathComp Analysis 1.19.0 | 1,263 |
| `analysis` | MathComp Analysis 1.19.0 | 2,767 |
| `finmap` | 2.2.4 | 1,171 |
| `zify` | 1.7.0+2.4+9.0 | 455 |
| `bigenough` | 1.0.4 | 15 |
| **合计** | | **45,228** |

翻译的对象是归纳类型、定义和定理的陈述：

- **定义和归纳类型**：连同内容一起翻译，在 Lean 中可以计算。
- **定理**：翻译陈述，不翻译证明。
- 它们用到的标准库声明会自动一起翻译。

例如，Rocq 中的

```coq
Lemma size_cat T (s1 s2 : seq T) : size (s1 ++ s2) = size s1 + size s2.
```

在 Lean 中成为

```lean
def Rocq.mathcomp.boot.seq.size_cat.statement.{u} : Prop :=
∀ (T : Sort u) (s1 s2 : list T), eq nat (size T (cat T s1 s2)) (addn (size T s1) (size T s2))
```

（为便于阅读，省略了名字的前缀。）

## 快速开始

环境要求：Linux x86_64（已在 Ubuntu 24.04 上使用），Python 3.10 以上，git，curl，内存 16 GB 以上，磁盘 15 GB。翻译不需要安装 Rocq。

**1. 安装 Lean 工具链管理器 elan**

```bash
curl -sSf https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh | sh -s -- -y --default-toolchain none
source ~/.elan/env
```

**2. 下载仓库，编译翻译器**（约 10 分钟，Lean 4.33.1 会自动下载）

```bash
git clone https://github.com/jackooo-dddd/rocq-Mathcomp.git
cd rocq-Mathcomp/translator
lake build Rocq2Lean Rocq2Lean:shared
cd ..
```

**3. 翻译**

```bash
mathcomp/run.sh boot        # 只翻译 boot，约 5 分钟
mathcomp/run.sh             # 翻译全部 12 个包，约 3.5 小时
```

也可以指定几个包，例如 `mathcomp/run.sh finmap field`；它们依赖的包会自动先翻译。

每完成一段就会保存。中断后再运行同一条命令，会从下一段继续。

`boot` 完成后的输出：

```text
package         targets   passed  narrowed  relaxed   reference
boot               7957     7957         5       69   same
```

- `passed`：通过 Lean 内核检查的声明数；
- `narrowed`、`relaxed`：带有相应标记的声明数，见[状态与标记](#状态与标记)；
- `reference`：与仓库自带的参考结果 `mathcomp/data/reference/` 的比较。

### 从旧版升级

若已运行过旧版，先重新编译翻译器，再选用新的工作目录，避免沿用旧版的模块和分段记录。

```bash
lake -d translator build Rocq2Lean Rocq2Lean:shared
export MATHCOMP_WORK="$PWD/work/stable"
mathcomp/run.sh
```

继续翻译时沿用同一个 `MATHCOMP_WORK`。下文中的 `work/` 指默认工作目录，使用上述设置时请换成 `work/stable/`。

## 查看结果

| 文件 | 内容 |
|---|---|
| `work/results.tsv` | 每个声明一行：包、Rocq 名字、Lean 名字、状态、标记 |
| `work/lean/MC_<包>_<段>.olean` | 翻译出的 Lean 模块 |
| `work/runs/MC_<包>_<段>/output.log` | 该段的运行日志 |

Lean 名字的规则：前面加 `Rocq.`，定理的陈述在后面加 `.statement`。准确的名字以 `work/results.tsv` 为准。

查看翻译结果时，写一个文件 `work/lean/View.lean`：

```lean
import MC_boot_1
#print Rocq.mathcomp.boot.ssrnat.leq
#print Rocq.mathcomp.boot.seq.size_cat.statement
```

然后在仓库根目录运行：

```bash
lake -d translator env bash -c 'LEAN_PATH=$LEAN_PATH:work/lean lean work/lean/View.lean'
```

## 参考结果

下表记录生成仓库参考数据时的结果和用时。当时 `solvable` 只生成一个模块，当前稳定版将它分为两段，全部 12 个包共生成 28 个模块。目标清单和参考表保持不变。

| 包 | 声明数 | 通过 | `NARROWED_STATEMENT` | `RELAXED_LEVEL` | 段数 | 用时 |
|---|---|---|---|---|---|---|
| `boot` | 7,957 | 7,957 | 5 | 69 | 1 | 4 分钟 |
| `order` | 3,896 | 3,896 | 0 | 14 | 1 | 3 分钟 |
| `finite_group` | 2,470 | 2,470 | 1 | 21 | 1 | 5 分钟 |
| `algebra` | 14,378 | 14,378 | 197 | 231 | 7 | 16 分钟 |
| `bigenough` | 15 | 15 | 0 | 0 | 1 | 不到 1 分钟 |
| `finmap` | 1,171 | 1,171 | 213 | 33 | 1 | 1 分钟 |
| `zify` | 455 | 455 | 0 | 2 | 1 | 不到 1 分钟 |
| `classical` | 5,263 | 5,263 | 1 | 18 | 1 | 3 分钟 |
| `reals` | 1,263 | 1,263 | 0 | 15 | 1 | 1 分钟 |
| `analysis` | 2,767 | 2,767 | 102 | 426 | 5 | 31 分钟 |
| `solvable` | 1,981 | 1,981 | 53 | 37 | 1 | 5 分钟 |
| `field` | 3,612 | 3,612 | 39 | 125 | 6 | 128 分钟 |
| **合计** | **45,228** | **45,228** | **611** | **991** | **27** | **约 3.3 小时** |

用时在 28 核、48 GB 内存的机器上测得；翻译本身是单线程的，内存最高约 11 GB。每个声明有时间上限，因此在速度不同的机器上，少数声明的标记可能与参考结果不同。

### 状态与标记

以下四种状态都表示通过：

| 状态 | 含义 | 声明数 |
|---|---|---|
| `TRANSLATED_AND_CHECKED` | 定义或归纳类型，内容完整 | 10,317 |
| `PENDING_KERNEL_CHECKED` | 定义或归纳类型，以用到的未证明定理为前提 | 15,775 |
| `STATEMENT_KERNEL_CHECKED` | 定理的陈述 | 3,960 |
| `STATEMENT_PENDING_KERNEL_CHECKED` | 定理的陈述，以用到的未证明定理为前提 | 15,176 |

MathComp 的结构中带有证明，所以许多声明会用到其他定理。这些定理的证明没有翻译，在 Lean 中作为前提出现，名字以 `RocqPremise.` 开头。

声明还可能带有两种关于宇宙层级的标记：

| 标记 | 含义 |
|---|---|
| `NARROWED_STATEMENT` | 某些宇宙层级被固定，陈述只对这些层级成立，比 Rocq 原陈述弱 |
| `RELAXED_LEVEL` | 陈述没有变弱；Lean 在引用处选择的层级不要求能由 Rocq 的宇宙约束推出 |

## 设置

运行脚本已包含全部设置，不需要另外配置。各项设置的含义、包的翻译顺序和处理流程见 [`docs/翻译流程与设置.md`](docs/翻译流程与设置.md)。

## 从 Rocq 重新导出

仓库自带从 Rocq 导出的数据（`mathcomp/data/export/`，压缩后 47 MB，分成若干份，脚本会自动合并），一般不需要重新导出。如需从 MathComp 的编译文件开始：

**1. 安装 Rocq 环境**，需要 opam 2.5、gcc、g++、make、libgmp-dev、pkg-config：

```bash
translator/scripts/setup-switch-mc
```

它建立名为 `rocq930-mc` 的 opam 环境。各个包的精确版本见 `rocq930-mc.opam-export`。

**2. 导出并翻译**

```bash
python3 mathcomp/tools/export_rocq.py -j 1                       # 结果：work/export/mathcomp.ndjson
python3 mathcomp/tools/prepare.py work/export/mathcomp.ndjson
mathcomp/run.sh
```

导出一个文件最多用约 14 GB 内存。内存充足时可用 `-j N` 同时导出 N 个文件。中断后再运行同一条命令，会从未完成的文件继续。

## 仓库结构

| 路径 | 内容 |
|---|---|
| `translator/` | 翻译器 Rocq2Lean：Lean 代码和 Rocq 导出插件 |
| `mathcomp/run.sh` | 运行入口 |
| `mathcomp/tools/` | 准备、翻译、比较、导出的脚本 |
| `mathcomp/data/` | 导出数据、各包的声明清单、参考结果 |
| `docs/` | 翻译流程、设置和翻译规则 |
| `rocq930-mc.opam-export` | Rocq 环境中每个包的精确版本 |

翻译规则：

- [直接对应的节点](docs/直接对应的节点.md)：变量、函数、应用、常量等
- [Case 节点](docs/Case节点.md)：`match`
- [Fix 节点](docs/Fix节点.md)：递归函数
- [归纳类型声明](docs/归纳类型声明.md)
- [宇宙层级翻译规则](docs/宇宙层级翻译规则.md)

## 版本

| 组件 | 版本 |
|---|---|
| Lean | 4.33.1 |
| Rocq | 9.3.0（OCaml 4.14.2） |
| rocq-stdlib | 9.2.0 |
| MathComp | 2.6.0 |
| MathComp Analysis（`classical`、`reals`、`analysis`） | 1.19.0 |
| finmap、bigenough | 2.2.4、1.0.4 |
| mathcomp-zify、micromega-plugin | 1.7.0+2.4+9.0、1.1.1 |
| Hierarchy Builder、rocq-elpi | 1.10.3、3.5.1 |
| Equations | 1.3.2+9.2（git d56dfc2c） |
| MetaRocq | git c18395ad |

## 许可

`mathcomp/data/` 中的数据由以下项目导出，遵循它们各自的许可证：

| 项目 | 许可证 |
|---|---|
| [MathComp](https://github.com/math-comp/math-comp)、[finmap](https://github.com/math-comp/finmap)、[bigenough](https://github.com/math-comp/bigenough)、[mathcomp-zify](https://github.com/math-comp/mczify) | CeCILL-B |
| [MathComp Analysis](https://github.com/math-comp/analysis) | CeCILL-C |

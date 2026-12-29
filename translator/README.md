# Rocq2Lean 翻译器

| 路径 | 内容 |
|---|---|
| `Rocq2Lean/` | 翻译器（Lean）：读入导出文件，翻译，交给 Lean 内核检查，写报告 |
| `rocq/exporter/` | Rocq 插件：把编译好的 Rocq 声明导出成文本文件，每个声明一行 |
| `scripts/setup-switch-mc` | 建立导出所需的 opam 环境 |

编译：

```bash
lake build Rocq2Lean Rocq2Lean:shared
```

用法见仓库根目录的 [`README.md`](../README.md)，翻译规则见 [`docs/`](../docs/)。

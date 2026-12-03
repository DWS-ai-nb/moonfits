# MoonFITS

MoonFITS 是面向 MoonBit 和 WebAssembly 的 FITS 科学数据读取库。它按字节范围读取观测数据，支持从同一个文件中定位多个 HDU、提取图像或数据立方体窗口、读取星表及光谱列，并核验 FITS 校验和。核心库依赖 MoonBit 标准库，命令行通过 Node.js 为 Wasm 提供文件范围读取。 [FITS 4.0 标准](https://fits.gsfc.nasa.gov/standard40/fits_standard40aa-le.pdf)

## 快速运行

需要 [MoonBit 1.0 RC](https://www.moonbitlang.com/blog/moonbit-1-0-rc)、Node.js 24 和 Python 3.10+。Python 用于生成示例和运行参考测试。

```sh
moon build cmd/mfits --target wasm --release --deny-warn
python examples/make_demo.py _build/demo.fits
node tools/mfits.mjs info _build/demo.fits
node tools/mfits.mjs window _build/demo.fits 0 1,1 2,2
node tools/mfits.mjs schema _build/demo.fits 1
node tools/mfits.mjs column _build/demo.fits 1 FLUX 0 3
```

示例窗口得到 `[null, "70", "100", "110"]`，其中 `null` 是图像的 `BLANK` 值。星表的 `FLUX` 列得到 `[0.5, 1.25, 3]`。CLI 还支持 `header`、`pixels`、`checksum` 和 `--raw`，完整参数见 `node tools/mfits.mjs --help`。

HDU、行列和像素索引从零开始，窗口坐标按 FITS 轴顺序传入，第一轴变化最快。JSON 中的整数与字节偏移使用十进制字符串，可保留超过 JavaScript 安全整数范围的精度。非有限浮点值编码为 `"NaN"`、`"Infinity"` 或 `"-Infinity"`。

## MoonBit 接入

在 `moon.pkg` 中导入 `"DWS-ai-nb/moonfits" @fits`，可以直接在本仓库或本地依赖中使用以下接口。`memory_source` 适合已有内存字节，`range_source` 接收一个稳定数据快照的长度和精确读区间回调。

```moonbit
fn image_cutout(bytes : Bytes) -> Array[@fits.Value] raise @fits.FitsError {
  let file = @fits.open_fits(@fits.memory_source(bytes))
  let image = file.image(0)
  image.read_window([1UL, 1UL][:], [2UL, 2UL][:])
}
```

`FitsFile::table` 提供列模式、列名索引和按行读取指定列。`FitsFile::stats` 返回实际读取次数与字节数。库的公开接口见 [pkg.generated.mbti](pkg.generated.mbti)。

## 实现范围

| 层级 | 已实现 |
| --- | --- |
| 文件 | 2880 字节块、80 字节头卡、多个 HDU、带引号的头卡值、`CONTINUE` 长字符串、`HIERARCH` 与原始头卡保留 |
| 图像 | 主图像、`IMAGE` 扩展、六种 `BITPIX`、任意维度窗口、`BSCALE/BZERO/BLANK` 与伪无符号图像 |
| ASCII 表 | `A/I/F/E/D` 列，按 `TBCOL` 处理列间空隙，读取空值与线性缩放 |
| 二进制表 | 字符、逻辑、位数组、整数、浮点、复数、固定向量与 `TDIM`、`P/Q` 变长数组和 `THEAP` |
| 校验 | 读取实际填充后的数据块，验证 `DATASUM` 与 `CHECKSUM`，区分缺失、匹配和不匹配 |

项目范围为 FITS 文件的只读访问。压缩扩展、随机组及其他扩展可以定位并按原始字节读取。类型化图像接口面向未压缩图像，表格接口返回存储顺序的向量和值，维度保存在列模式中。默认上限为 1,024 个 HDU、16 MiB 头区、每次范围读取 8 MiB、每次数据结果 65,536 个值，调用方可以调整 `Limits`。 [NASA 校验和约定](https://fits.gsfc.nasa.gov/registry/checksum.html)

## 复现测试

```sh
moon test --target js --deny-warn
moon test --target wasm --deny-warn
moon build cmd/mfits --target wasm --release --deny-warn
python -m pip install astropy==7.2.0
python tools/interop.py
```

独立测试由 Astropy 写出多 HDU 文件，逐值比较数据立方体窗口、浮点图像、无符号 64 位整数、ASCII 表、二进制向量和变长堆数组。它同时验证 6 个 HDU 的校验和及截断、坏堆描述符和字节修改产生的失败路径。 [Astropy FITS 文档](https://docs.astropy.org/en/stable/io/fits/)

使用 NASA 公开的 HST/NICMOS 与 IUE/LWP 样本可以复现真实数据测试。样本的 SHA-256 固定在测试脚本中，可以通过 `python tools/interop.py --nicmos PATH --iue PATH` 加入验证。 [NICMOS 图像](https://fits.gsfc.nasa.gov/samples/NICMOSn4hk12010_mos.fits) · [IUE 光谱](https://fits.gsfc.nasa.gov/samples/IUElwp25637mxlo.fits)

| 真实样本 | 验证结果 |
| --- | --- |
| HST/NICMOS | 5 个图像扩展的布局与 Astropy 一致，从其中 3 个扩展摘取窗口逐值一致。读取 `TIME` 扩展的 6×5 窗口总共取 **54,840 / 1,198,080 字节**，含全部 HDU 头区。 |
| IUE/LWP | 光谱表的波长字段与 `QUALITY`、`FLUX` 两个各 640 项的向量逐值一致。 |

本项目采用 [MIT](LICENSE) 许可。格式实现依据公开规范，Astropy 只作为独立验收参考。 [十二月黑客松申报书](docs/december-proposal.md)

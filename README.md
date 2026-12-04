# MoonFITS

MoonFITS 是面向 MoonBit 和 WebAssembly 的 FITS 观测归档查询库。给定天球坐标可以从 HTTP(S) 归档中提取图像窗口或导出带坐标的独立 FITS 子图，也可按行列读取星表和光谱数组。MoonBit 核心完成 HDU 区间寻址、WCS 变换与数据编解码，Node.js 宿主提供本地文件或 HTTP 字节范围。 [FITS 4.0 标准](https://fits.gsfc.nasa.gov/standard40/fits_standard40aa-le.pdf) [FITS WCS](https://science.data.nasa.gov/fits/documentation/wcs)

`MoonAstroFITS` 已提供 FITS 内存解析、图像和二进制表读写。MoonFITS 的申报范围以远程版本一致性和按坐标或列查询为主，具体重合项、源码入口和验收证据见 [生态对照](docs/ecosystem.md)。

## 快速运行

需要 [MoonBit 1.0 RC](https://www.moonbitlang.com/blog/moonbit-1-0-rc)、Node.js 24 和 Python 3.10+。Python 用于生成示例和运行参考测试。

```sh
moon build cmd/mfits --target wasm --release --deny-warn
python examples/make_demo.py _build/demo.fits
node tools/mfits.mjs info _build/demo.fits
node tools/mfits.mjs window _build/demo.fits 0 1,1 2,2
node tools/mfits.mjs sky _build/demo.fits 0 120 -20 2 2
node tools/mfits.mjs schema _build/demo.fits 1
node tools/mfits.mjs column _build/demo.fits 1 FLUX 0 3
python examples/run_cases.py
```

示例像素窗口得到 `[null, "70", "100", "110"]`，其中 `null` 是图像的 `BLANK` 值。天区窗口得到 `["10", "20", "50", null]`。星表的 `FLUX` 列得到 `[0.5, 1.25, 3]`。三个可运行场景覆盖天区预览、提取定长或变长表列和重开导出的 FITS 子图。完整参数见 `node tools/mfits.mjs --help`。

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

`FitsFile::sky_cutout` 提供天区定位与窗口读取，`FitsFile::sky_cutout_fits` 返回独立子图字节，`FitsFile::table` 提供列模式和按行读取指定列。`FitsFile::stats` 返回核心的读取次数与字节数。 [公开接口](pkg.generated.mbti)

## 远程查询

把命令行的文件位置替换为 HTTP(S) URL 即可访问远程归档。源站须返回单段 `206`、完整的 `Content-Range` 和强 `ETag`。首次请求取一个 2880 字节 FITS 头块，后续请求发送 `If-Match`，并校验区间、总长、版本和响应体字节数。返回 `200` 全量文件、检测到对象变化或响应与请求不一致会结束查询。结果的 `http` 字段记录实际成功的 GET 次数与 HTTP 数据体字节数。 [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110.html)

URL 后可加 `--header-ahead=N`（1–16）。默认每次读取一个头块。适当增加预读量可以减少高延迟源的请求往返，也会增加预取字节。测试中的变长列查询由 11 个 GET 降为 5 个 GET，响应体由 25,952 字节增至 46,080 字节。

`sky` 接受当前 HDU 坐标系下的经纬度（度）与像素宽高，使用最接近的像素作为中心并裁剪到图像边缘。`world` 将零基像素坐标映射到该坐标系。支持无畸变的二维 `TAN`、正交 `SIN`、`ARC`、`STG`、`ZEA`，含 `CD`、`PC+CDELT`、旧式 `CROTA2`、轴交换和 `LONPOLE`。 [支持边界](docs/ecosystem.md)

`export-sky` 在一样的坐标和尺寸参数后接收一个新文件路径。例如 `node tools/mfits.mjs export-sky _build/demo.fits 0 120 -20 2 2 _build/cutout.fits`。子图保留原始像素位模式和缩放、空值、单位，将 `CRPIX` 平移到新原点。CLI 以独占创建和同目录链接完成输出，目标路径必须可新建。

## 实现范围

| 层级 | 已实现 |
| --- | --- |
| 远程与天区 | 固定快照的 HTTP Range、头区预读、二维 WCS 正反变换、天区与像素窗口、表列和堆区投影、独立 FITS 子图导出 |
| 文件 | 2880 字节块、80 字节头卡、多个 HDU、带引号的头卡值、`CONTINUE` 长字符串、`HIERARCH` 与原始头卡保留 |
| 图像 | 主图像、`IMAGE` 扩展、六种 `BITPIX`、任意维度窗口、`BSCALE/BZERO/BLANK` 与伪无符号图像 |
| ASCII 表 | `A/I/F/E/D` 列，按 `TBCOL` 处理列间空隙，读取空值与线性缩放 |
| 二进制表 | 字符、逻辑、位数组、整数、浮点、复数、固定向量与 `TDIM`、`P/Q` 变长数组和 `THEAP` |
| 校验 | 读取实际填充后的数据块，验证 `DATASUM` 与 `CHECKSUM`，区分缺失、匹配和不匹配 |

源归档以只读方式访问。压缩扩展、随机组及其他扩展可以定位并按原始字节读取。类型化图像接口面向未压缩图像，表格接口返回存储顺序的向量和值，维度保存在列模式中。默认上限为 1,024 个 HDU、16 MiB 头区、每次范围读取 8 MiB、每次数据结果 65,536 个值，调用方可以调整 `Limits`。旧文件若有异常可选头卡，CLI 的 `--preserve-malformed-cards` 会保留原文，结构校验继续生效。 [NASA 校验和约定](https://fits.gsfc.nasa.gov/registry/checksum.html)

## 复现测试

```sh
moon test --target js --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon build cmd/mfits --target wasm --release --deny-warn
python -m pip install astropy==7.2.0
python tools/interop.py
python tools/remote_interop.py
```

独立测试由 Astropy 写出多 HDU 文件，逐值比较数据立方体窗口、浮点图像、无符号 64 位整数、ASCII 表、二进制向量和变长堆数组。它同时验证 6 个 HDU 的校验和及截断、坏堆描述符和字节修改产生的失败路径。 [Astropy FITS 文档](https://docs.astropy.org/en/stable/io/fits/)

远程测试通过本地 HTTP 服务和真实 TCP 请求读取 Astropy 写出的归档。8×6 天区窗口的网络数据量为 **2,976 / 2,102,400 字节**，共 7 个 GET。变长表列测试在读取头区之后只传输 16 字节描述符和 16 字节数据。五种投影与 WCSLIB 逐点对照，测试阈值为 `1e-9` 度。另验证全量回退、短响应、偏移不匹配、弱 ETag、对象替换及内容编码错误的处理。 [测试源码](tools/remote_interop.py)

同一脚本也验证过 Astropy 文档中的公开 HST 云归档。经 HTTPS 按天球坐标裁出 4×3 区域，12 个像素与 Astropy `section` 一致，51 个 GET 共取 **138,288 / 224,202,240 字节**。安装 `fsspec` 与 `aiohttp` 后，用 `python tools/remote_interop.py --public-hst` 复现。 [Astropy 云归档示例](https://docs.astropy.org/en/stable/io/fits/usage/cloud.html)

使用 NASA 公开的 HST/NICMOS 与 IUE/LWP 样本可以复现真实数据测试。样本的 SHA-256 固定在测试脚本中，可以通过 `python tools/interop.py --nicmos PATH --iue PATH` 加入验证。 [NICMOS 图像](https://fits.gsfc.nasa.gov/samples/NICMOSn4hk12010_mos.fits) · [IUE 光谱](https://fits.gsfc.nasa.gov/samples/IUElwp25637mxlo.fits)

| 真实样本 | 验证结果 |
| --- | --- |
| HST/NICMOS | 5 个图像扩展的布局与 Astropy 一致，从其中 3 个扩展摘取窗口逐值一致。读取 `TIME` 扩展的 6×5 窗口总共取 **54,840 / 1,198,080 字节**，含全部 HDU 头区。 |
| IUE/LWP | 光谱表的波长字段与 `QUALITY`、`FLUX` 两个各 640 项的向量逐值一致。 |

本项目采用 [MIT](LICENSE) 许可。格式实现依据公开规范，Astropy 只作为独立验收参考。 [十二月黑客松申报书](docs/december-proposal.md)

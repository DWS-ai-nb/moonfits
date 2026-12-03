# MoonFITS · FITS 科学数据读取库

**2026 年 12 月 MoonBit 黑客松**　｜　**申报人** 顿文爽（`DWS-ai-nb`）　｜　**许可证** MIT

**公开仓库** [DWS-ai-nb/moonfits](https://github.com/DWS-ai-nb/moonfits)

## 需求与生态价值

天文观测归档会把主图像、误差图层、光谱和星表放在同一个 FITS 文件中。数据预览、图像标注和轻量科学工具经常只需某个图像窗口或某几行的指定列。本项目在 MoonBit 中实现可嵌入的 FITS 4.0 读取核心，宿主提供按范围取字节的回调即可消费这些数据。对只部署 Wasm 模块的场景，核心能直接读取科学文件，参考验证工具 Astropy 与部署运行时分离。 [FITS 4.0 标准](https://fits.gsfc.nasa.gov/standard40/fits_standard40aa-le.pdf) [Astropy FITS](https://docs.astropy.org/en/stable/io/fits/)

## 技术路线与已完成范围

**文件与图像。** 按 2880 字节边界扫描头区，从 `BITPIX`、`NAXISn`、`PCOUNT/GCOUNT` 计算数据长度和下一 HDU 偏移。图像支持六种 `BITPIX`、任意维度窗口及 `BSCALE/BZERO/BLANK`，用 `UInt64` 表示地址，保留伪无符号 64 位像素值。窗口按首轴连续区间读取。

**表格与校验。** ASCII 表根据 `TBCOL/TFORM` 求字段位置。二进制表支持位数组、复数、定长向量和 `TDIM`，以 `P/Q` 描述符和 `THEAP` 计算变长数组地址并检查范围。选择读取单列时只取该列和必要的堆区数据。完整性检查覆盖填充后的数据块，分别报告 `DATASUM` 与 `CHECKSUM` 的状态。 [NASA FITS 校验和约定](https://fits.gsfc.nasa.gov/registry/checksum.html)

**边界与交付。** 本期交付 FITS 标准主图像、未压缩图像扩展、ASCII 表与二进制表的只读接口，以及可运行的 Wasm 命令行。压缩扩展和随机组保留 HDU 定位和原始区间访问。给头区、读取长度、解析值数和校验读取量设置可配置预算。

## 验收证据

- `moon test --target js --deny-warn` 和 `moon test --target wasm --deny-warn` 验证范围边界、精确整数、异常输入和校验算法。独立脚本使用 Astropy 7.2.0 生成 6 个 HDU，逐值对照主要字段并核验 6 组校验和。
- NASA HST/NICMOS 样本的 5 个图像扩展通过布局对照，指定窗口逐值一致。`TIME` 图层的 6×5 窗口连同头区读取 **54,840 / 1,198,080 字节**。IUE 光谱样本的波长、两组各 640 项的质量与通量向量也逐值一致。 [NASA FITS 样本](https://fits.gsfc.nasa.gov/fits_samples.html)
- 仓库包含原始可生成示例、CLI 快速开始与自动测试。后续验收优先扩充有来源的 FITS 样本和跨运行时测试，通过同一组 Astropy 对照保留可复现证据。

"""Writes small synthetic DNG (camera RAW) files with pidng: a flat Bayer
pattern with a gradient, no real camera data. Usage: make_dng.py <file> ..."""
import sys

import numpy as np
from pidng.core import RAW2DNG, DNGTags, Tag
from pidng.defs import (CalibrationIlluminant, CFAPattern, DNGVersion, Orientation,
                        PhotometricInterpretation, PreviewColorSpace)

for target in sys.argv[1:]:
    width, height, bpp = 1024, 768, 12
    ramp = np.linspace(400, 3800, width, dtype=np.float64)
    raw = np.tile(ramp, (height, 1)).astype(np.uint16)
    raw[height // 3: 2 * height // 3, ::3] = 300  # stripes, as in the JPEG fixtures
    ccm = [[19549, 10000], [-7877, 10000], [-2582, 10000],
           [-5724, 10000], [10121, 10000], [1917, 10000],
           [-1267, 10000], [-110, 10000], [6621, 10000]]
    t = DNGTags()
    t.set(Tag.ImageWidth, width)
    t.set(Tag.ImageLength, height)
    t.set(Tag.TileWidth, width)
    t.set(Tag.TileLength, height)
    t.set(Tag.Orientation, Orientation.Horizontal)
    t.set(Tag.PhotometricInterpretation, PhotometricInterpretation.Color_Filter_Array)
    t.set(Tag.SamplesPerPixel, 1)
    t.set(Tag.BitsPerSample, bpp)
    t.set(Tag.CFARepeatPatternDim, [2, 2])
    t.set(Tag.CFAPattern, CFAPattern.RGGB)
    t.set(Tag.BlackLevel, 256)
    t.set(Tag.WhiteLevel, (1 << bpp) - 1)
    t.set(Tag.ColorMatrix1, ccm)
    t.set(Tag.CalibrationIlluminant1, CalibrationIlluminant.D65)
    t.set(Tag.AsShotNeutral, [[1, 1], [1, 1], [1, 1]])
    t.set(Tag.BaselineExposure, [[-150, 100]])
    t.set(Tag.Make, "Synthetic")
    t.set(Tag.Model, "Checklist")
    t.set(Tag.DNGVersion, DNGVersion.V1_4)
    t.set(Tag.DNGBackwardVersion, DNGVersion.V1_2)
    t.set(Tag.PreviewColorSpace, PreviewColorSpace.sRGB)
    folder, _, name = target.rpartition("/")
    stem = name[:-4] if name.lower().endswith(".dng") else name
    converter = RAW2DNG()
    converter.options(t, path=folder + "/", compress=False)
    converter.convert(raw, filename=stem)
    print(f"FIXTURE wrote {name}")

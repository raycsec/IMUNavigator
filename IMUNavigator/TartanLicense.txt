# TartanIMU · Core ML

[Model card and weight license](https://huggingface.co/Tartan-IMU/TartanIMU/tree/556a9e89c85d35ad83b7d05c852194165a6601cd) · [Reference implementation](https://github.com/superxslam/TartanIMU/tree/8a8025000f85d2c6b0692b88e15c2c91e761f7d7)

Source checkpoint unified.pt, wdfix2. SHA-256 ca8cc3e15a42ec91c0cda4c63ade1b068ea92039469104b40ea63f18130e97f4.

Run `python Tools/convert_tartan.py /path/to/unified.pt` with torch 2.8.0, NumPy 2.5.5 and coremltools 9.0. The export retains the shared encoder, two recurrent layers and the human and car heads with FP16 weights. It accepts 240 channel-major IMU values and 512 recurrent values. Output order is human xyz, car xyz, then the new recurrent state. The CI comparison uses four synthetic windows with a PyTorch reference. This checks conversion fidelity only. The source model was evaluated on its challenge dataset. No iPhone subway accuracy claim is implied.

## MIT License

Copyright (c) Shibo Zhao

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

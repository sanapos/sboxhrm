# Giọng Việt có sẵn trong app (`assets/voice/`)

App tự ghép tiếng thành câu, đọc được cả khi mất mạng. Khách chọn giọng trong bảng «Giọng đọc» của màn bếp.
Chưa chọn gì («Tự động») thì máy đọc được tiếng Việt vẫn đọc bằng bộ đọc của máy; máy không đọc được
(ví dụ Sunmi D2, T2) dùng `vi.svp`.

| Tệp | Giọng | Nguồn |
| --- | --- | --- |
| `vi.svp` | Nữ miền Bắc | Piper VAIS-1000 |
| `nu-bac.sva` | Nữ miền Bắc 2 | VieNeu-TTS, giọng Mai Anh |
| `nam-bac.sva` | Nam miền Bắc | VieNeu-TTS, giọng Minh Đức |
| `nu-nam.sva` | Nữ miền Nam | VieNeu-TTS, giọng Thùy Dung |
| `nam-nam.sva` | Nam miền Nam | VieNeu-TTS, giọng Minh Triết |

`.svp` dùng ngay (âm thanh 4 bit một mẫu, khoảng 16 MB). `.sva` nén Opus cho nhẹ app (khoảng 5 MB); lần chọn đầu
tiên Android bung ra thành `.svp` trong bộ nhớ riêng của app (`VoiceUnpack.kt`).

## Nguồn

### Piper VAIS-1000

- Mô hình: Piper `vi_VN-vais1000-medium` (rhasspy/piper-voices trên Hugging Face),
  SHA-256 `0567643f67b8329a46b3f0b549befc58e1e7e21ef558677768068d23a41d8471`.
- Dữ liệu huấn luyện: VAIS-1000 Vietnamese Speech Synthesis Corpus, giấy phép CC BY 4.0
  (https://ieee-dataport.org/documents/vais-1000-vietnamese-speech-synthesis-corpus). Cần ghi nguồn khi phát hành.
- Trang của mô hình không ghi giấy phép riêng cho chính tệp mô hình; chỉ ghi giấy phép của bộ dữ liệu.
- `piper-tts` (GPL-3.0) chỉ chạy trên máy tính để tạo tệp, không nằm trong app.

### VieNeu-TTS v3 Turbo

- Mô hình `pnnbao-ump/VieNeu-TTS-v3-Turbo` trên Hugging Face, thư mục `onnx`, giấy phép Apache-2.0
  (`LICENSE-VieNeu-TTS`, `NOTICE-VieNeu-TTS`). Bộ giải mã âm thanh: MOSS-Audio-Tokenizer-Nano-ONNX, Apache-2.0.
- Trang mô hình ghi: các giọng mẫu có sự đồng ý của người đọc, âm thanh tạo ra được dùng cho mục đích thương mại.
  Bộ dữ liệu huấn luyện không được công bố chi tiết.
- Mô hình chỉ chạy trên máy tính để tạo tệp, không nằm trong app. App ghi nguồn ở cuối bảng «Giọng đọc».

## Tạo lại

```
python build_pack.py synth <giọng.onnx> <thư mục tạm> 0 4     (chạy cả bốn phần 0..3, song song được)
python build_pack.py pack <thư mục tạm> ../../assets/voice/vi.svp

python build_vieneu.py <thư mục mô hình> <Piper.onnx> "Mai Anh" <thư mục tạm> 0 20     (cả 20 phần 0..19)
python build_vieneu.py <thư mục mô hình> <Piper.onnx> "Mai Anh" <thư mục tạm> redo     (đọc lại những tiếng chưa đạt)
python build_pack.py small <thư mục tạm> ../../assets/voice/nu-bac.sva
```

Mỗi tiến trình `build_vieneu.py` dùng khoảng 2 GB bộ nhớ; đủ một giọng mất gần một giờ trên máy 12 luồng.

Rồi chép tệp sang `flutter_pos/assets/voice/`. Thêm cụm từ đọc liền hơi: sửa `phrases.txt`.
Thêm tên nước ngoài: sửa `_foreign` trong `lib/utils/pos_voice_text.dart` (cả hai app) rồi tạo lại gói.

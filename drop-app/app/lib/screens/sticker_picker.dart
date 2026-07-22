import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:crop_image/crop_image.dart';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'dart:ui' as ui;

class StickerPicker extends StatefulWidget {
  final Function(String path, bool isAsset) onStickerSelected;

  const StickerPicker({super.key, required this.onStickerSelected});

  @override
  State<StickerPicker> createState() => _StickerPickerState();
}

class _StickerPickerState extends State<StickerPicker> {
  List<String> bundledStickers = [
    'assets/stickers/thumbs_up.png',
    'assets/stickers/cat.png',
  ];
  List<String> customStickers = [];

  @override
  void initState() {
    super.initState();
    _loadCustomStickers();
  }

  Future<void> _loadCustomStickers() async {
    final dir = await getApplicationDocumentsDirectory();
    final customDir = Directory('${dir.path}/custom_stickers');
    if (await customDir.exists()) {
      final files = customDir.listSync();
      setState(() {
        customStickers = files.where((f) => f.path.endsWith('.png')).map((e) => e.path).toList();
      });
    }
  }

  Future<void> _createCustomSticker() async {
    FilePickerResult? result = await FilePicker.platform.pickFiles(type: FileType.image);
    if (result != null && result.files.single.path != null) {
      final imageFile = File(result.files.single.path!);
      
      if (!mounted) return;
      
      final controller = CropController(
        aspectRatio: 1,
        defaultCrop: const Rect.fromLTRB(0.0, 0.0, 1.0, 1.0),
      );

      final croppedUiImage = await showDialog<ui.Image>(
        context: context,
        builder: (context) {
          return AlertDialog(
            backgroundColor: const Color(0xFF1E1E1E),
            title: const Text("Crop Sticker", style: TextStyle(color: Colors.white)),
            content: SizedBox(
              width: 300,
              height: 300,
              child: CropImage(
                controller: controller,
                image: Image.file(imageFile),
                paddingSize: 25.0,
                alwaysMove: true,
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text("Cancel")),
              TextButton(
                onPressed: () async {
                  final bitmap = await controller.croppedBitmap();
                  Navigator.pop(context, bitmap);
                },
                child: const Text("Create"),
              ),
            ],
          );
        }
      );

      if (croppedUiImage != null) {
        final byteData = await croppedUiImage.toByteData(format: ui.ImageByteFormat.png);
        if (byteData != null) {
          final buffer = byteData.buffer.asUint8List();
          final dir = await getApplicationDocumentsDirectory();
          final customDir = Directory('${dir.path}/custom_stickers');
          if (!await customDir.exists()) {
            await customDir.create();
          }
          final savePath = '${customDir.path}/sticker_${DateTime.now().millisecondsSinceEpoch}.png';
          await File(savePath).writeAsBytes(buffer);
          _loadCustomStickers();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 300,
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        color: Color(0xFF2D2D2D),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text("Stickers", style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              TextButton.icon(
                onPressed: _createCustomSticker,
                icon: const Icon(Icons.add, color: Colors.blue),
                label: const Text("Create", style: TextStyle(color: Colors.blue)),
              )
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                mainAxisSpacing: 16,
                crossAxisSpacing: 16,
              ),
              itemCount: bundledStickers.length + customStickers.length,
              itemBuilder: (context, index) {
                if (index < bundledStickers.length) {
                  final path = bundledStickers[index];
                  return InkWell(
                    onTap: () {
                      Navigator.pop(context);
                      widget.onStickerSelected(path, true);
                    },
                    child: Image.asset(path),
                  );
                } else {
                  final path = customStickers[index - bundledStickers.length];
                  return InkWell(
                    onTap: () {
                      Navigator.pop(context);
                      widget.onStickerSelected(path, false);
                    },
                    child: Image.file(File(path)),
                  );
                }
              },
            ),
          )
        ],
      ),
    );
  }
}

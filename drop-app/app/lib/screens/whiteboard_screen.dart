import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:app/src/rust/api/board.dart';

class WhiteboardScreen extends StatefulWidget {
  final String conversationId;
  final RTCDataChannel dataChannel;
  final ValueNotifier<int> updateNotifier;

  const WhiteboardScreen({
    super.key,
    required this.conversationId,
    required this.dataChannel,
    required this.updateNotifier,
  });

  @override
  State<WhiteboardScreen> createState() => _WhiteboardScreenState();
}

class _WhiteboardScreenState extends State<WhiteboardScreen> {
  List<Stroke> _strokes = [];
  Stroke? _currentStroke;
  
  String _selectedColor = '#00FFCC'; // Default Teal
  double _selectedWidth = 3.0; // Default Medium
  bool _isEraser = false;

  final List<String> _colors = [
    '#00FFCC', // Neon Teal
    '#FF003C', // Cyberpunk Red
    '#FCEE0A', // Neon Yellow
    '#B026FF', // Neon Purple
    '#FFFFFF', // White
  ];

  @override
  void initState() {
    super.initState();
    _refreshBoard();
    widget.updateNotifier.addListener(_refreshBoard);
  }

  @override
  void dispose() {
    widget.updateNotifier.removeListener(_refreshBoard);
    super.dispose();
  }

  void _refreshBoard() {
    setState(() {
      _strokes = getStrokes(conversationId: widget.conversationId);
    });
  }

  void _clearBoard() {
    final update = clearBoard(conversationId: widget.conversationId);
    widget.dataChannel.send(RTCDataChannelMessage.fromBinary(update));
    _refreshBoard();
  }

  void _onPanStart(DragStartDetails details) {
    setState(() {
      _currentStroke = Stroke(
        points: [StrokePoint(x: details.localPosition.dx, y: details.localPosition.dy)],
        color: _isEraser ? 'ERASER' : _selectedColor,
        width: _isEraser ? 20.0 : _selectedWidth, // Eraser is thicker
      );
      _strokes.add(_currentStroke!);
    });
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (_currentStroke != null) {
      setState(() {
        _currentStroke!.points.add(StrokePoint(x: details.localPosition.dx, y: details.localPosition.dy));
      });
    }
  }

  void _onPanEnd(DragEndDetails details) {
    if (_currentStroke != null) {
      final update = addStroke(conversationId: widget.conversationId, stroke: _currentStroke!);
      widget.dataChannel.send(RTCDataChannelMessage.fromBinary(update));
      _currentStroke = null;
      _refreshBoard();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D0D0D), // Deep cyberpunk background
      body: SafeArea(
        child: Stack(
          children: [
            // Drawing Area
            Positioned.fill(
              child: GestureDetector(
                onPanStart: _onPanStart,
                onPanUpdate: _onPanUpdate,
                onPanEnd: _onPanEnd,
                child: CustomPaint(
                  painter: BoardPainter(_strokes),
                  size: Size.infinite,
                ),
              ),
            ),

            // Top Bar (Close and Clear)
            Positioned(
              top: 16, left: 16, right: 16,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, color: Color(0xFFFF003C)),
                    onPressed: _clearBoard,
                    tooltip: 'Clear Board',
                  ),
                ],
              ),
            ),

            // Bottom Toolbar (Tools)
            Positioned(
              bottom: 30, left: 16, right: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(color: const Color(0xFF333333), width: 1),
                  boxShadow: [
                    BoxShadow(color: Colors.black.withOpacity(0.5), blurRadius: 10, offset: const Offset(0, 5))
                  ],
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    // Brush Sizes
                    _buildSizeToggle(2.0, Icons.circle, 8),
                    _buildSizeToggle(5.0, Icons.circle, 14),
                    _buildSizeToggle(10.0, Icons.circle, 20),
                    
                    Container(width: 1, height: 30, color: Colors.white24),

                    // Colors
                    for (final colorHex in _colors)
                      _buildColorToggle(colorHex),

                    Container(width: 1, height: 30, color: Colors.white24),

                    // Eraser
                    GestureDetector(
                      onTap: () {
                        setState(() { _isEraser = true; });
                      },
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _isEraser ? Colors.white24 : Colors.transparent,
                        ),
                        child: const Icon(Icons.phonelink_erase, color: Colors.white),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSizeToggle(double width, IconData icon, double iconSize) {
    bool isSelected = !_isEraser && _selectedWidth == width;
    return GestureDetector(
      onTap: () {
        setState(() {
          _isEraser = false;
          _selectedWidth = width;
        });
      },
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: isSelected ? Colors.white24 : Colors.transparent,
        ),
        child: Icon(icon, size: iconSize, color: Colors.white),
      ),
    );
  }

  Widget _buildColorToggle(String hexStr) {
    Color c = _parseColor(hexStr);
    bool isSelected = !_isEraser && _selectedColor == hexStr;
    return GestureDetector(
      onTap: () {
        setState(() {
          _isEraser = false;
          _selectedColor = hexStr;
        });
      },
      child: Container(
        width: 32, height: 32,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: c,
          border: Border.all(
            color: isSelected ? Colors.white : Colors.transparent, 
            width: 3
          ),
        ),
      ),
    );
  }

  Color _parseColor(String hex) {
    String cleanHex = hex.replaceAll('#', '');
    if (cleanHex.length == 6) cleanHex = 'FF' + cleanHex;
    return Color(int.parse(cleanHex, radix: 16));
  }
}

class BoardPainter extends CustomPainter {
  final List<Stroke> strokes;
  BoardPainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.saveLayer(Offset.zero & size, Paint()); // Save layer for BlendMode.clear to work correctly

    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      final path = Path();
      path.moveTo(stroke.points[0].x, stroke.points[0].y);
      for (int i = 1; i < stroke.points.length; i++) {
        path.lineTo(stroke.points[i].x, stroke.points[i].y);
      }
      
      final paint = Paint()
        ..strokeWidth = stroke.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (stroke.color == 'ERASER') {
        paint.blendMode = BlendMode.clear;
        paint.color = Colors.transparent;
      } else {
        paint.color = _parseColor(stroke.color);
      }
      
      canvas.drawPath(path, paint);
    }
    
    canvas.restore(); // Restore layer after compositing
  }

  Color _parseColor(String hex) {
    String cleanHex = hex.replaceAll('#', '');
    if (cleanHex.length == 6) cleanHex = 'FF' + cleanHex;
    return Color(int.parse(cleanHex, radix: 16));
  }

  @override
  bool shouldRepaint(covariant BoardPainter oldDelegate) => true;
}

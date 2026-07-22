import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:app/src/rust/api/client.dart';
import 'package:app/src/rust/api/board.dart';
import 'package:app/src/rust/frb_generated.dart';
import 'package:app/settings_screen.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:app/screens/whiteboard_screen.dart';
import 'dart:io';
import 'package:app/theme.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:record/record.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:app/screens/sticker_picker.dart';
import 'package:http/http.dart' as http;
import 'package:app/screens/auth_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  
  final prefs = await SharedPreferences.getInstance();
  final phone = prefs.getString('user_phone');
  final profileDone = prefs.getBool('profile_setup_done') ?? false;
  
  Widget initialScreen;
  if (phone == null) {
    initialScreen = const AuthScreen();
  } else if (!profileDone) {
    initialScreen = ProfileSetupScreen(phone: phone);
  } else {
    // We will initialize the client in ModernChatScreen since it's async
    initialScreen = ModernChatScreen(deviceId: phone);
  }
  
  runApp(DropApp(initialScreen: initialScreen));
}

class DropApp extends StatelessWidget {
  final Widget initialScreen;
  const DropApp({super.key, required this.initialScreen});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeManager().themeModeNotifier,
      builder: (context, themeMode, _) {
        return ValueListenableBuilder<Color>(
          valueListenable: ThemeManager().primaryColorNotifier,
          builder: (context, primaryColor, _) {
            final isDark = themeMode == ThemeMode.dark;
            
            return MaterialApp(
              title: 'Drop Chat',
              debugShowCheckedModeBanner: false,
              themeMode: themeMode,
              theme: ThemeData(
                brightness: Brightness.light,
                scaffoldBackgroundColor: const Color(0xFFFAF9F1), // Cream background
                primaryColor: primaryColor,
                colorScheme: ColorScheme.light(
                  primary: primaryColor,
                  surface: const Color(0xFFFFFFFF),
                ),
                fontFamily: 'Roboto', // Modern font
                appBarTheme: const AppBarTheme(
                  backgroundColor: Color(0xFFFFFFFF),
                  elevation: 0,
                  iconTheme: IconThemeData(color: Colors.black87),
                ),
              ),
              darkTheme: ThemeData(
                brightness: Brightness.dark,
                scaffoldBackgroundColor: const Color(0xFF1E1E1E), // Dark background
                primaryColor: primaryColor,
                colorScheme: ColorScheme.dark(
                  primary: primaryColor,
                  surface: const Color(0xFF2D2D2D),
                ),
                fontFamily: 'Roboto', // Modern font
                appBarTheme: const AppBarTheme(
                  backgroundColor: Color(0xFF2D2D2D),
                  elevation: 0,
                  iconTheme: IconThemeData(color: Colors.white70),
                ),
              ),
              home: initialScreen,
            );
          },
        );
      },
    );
  }
}

class ModernChatScreen extends StatefulWidget {
  final String deviceId;
  final ChatClient? client;
  const ModernChatScreen({super.key, required this.deviceId, this.client});

  @override
  State<ModernChatScreen> createState() => _ModernChatScreenState();
}

class _ModernChatScreenState extends State<ModernChatScreen> {
  late final TextEditingController _deviceController; // Used as Username now
  final TextEditingController _passwordController = TextEditingController();
  bool _isLogin = true;
  bool _isLoading = false;
  final TextEditingController _newContactController = TextEditingController();
  final TextEditingController _messageController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  ChatClient? _client;
  String _status = "DISCONNECTED";
  
  List<String> _contacts = ['deviceB'];
  List<(String, String, String)> _groups = [];
  int _mobileTab = 1;
  String? _selectedContact;
  List<ChatMessage> _messages = [];
  StreamSubscription? _messageSub;
  ChatMessage? _replyingTo;

  // WebRTC State
  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  bool _inCall = false;
  String? _incomingCallOffer;

  // Audio Recording State
  final _audioRecorder = AudioRecorder();
  final _audioPlayer = AudioPlayer();
  bool _isRecording = false;

  String? _callRemoteId;
  List<RTCIceCandidate> _remoteCandidates = [];
  
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  bool _isMicMuted = false;
  bool _isVideoMuted = false;
  bool _isScreenSharing = false;
  MediaStream? _screenStream;
  RTCDataChannel? _dataChannel;
  final ValueNotifier<int> _boardUpdateNotifier = ValueNotifier<int>(0);
  bool _isDisappearingEnabled = false;
  final TextEditingController _statusController = TextEditingController();
  Timer? _cleanupTimer;

  // Phase 2 state
  Map<String, Map<String, dynamic>> _presence = {};
  Map<String, bool> _typing = {};

  bool _lastTypingState = false;

  @override
  void initState() {
    super.initState();
    _deviceController = TextEditingController(text: widget.deviceId);
    
    _messageController.addListener(() {
      final isTyping = _messageController.text.isNotEmpty;
      if (isTyping != _lastTypingState) {
        _lastTypingState = isTyping;
        if (_client != null && _selectedContact != null) {
          _client!.sendTypingIndicator(url: 'ws://127.0.0.1:3000/ws', targetDeviceId: _selectedContact!, isTyping: isTyping);
        }
      }
    });

    _initRenderers();
    if (widget.client != null) {
      _client = widget.client;
      _status = "CONNECTED";
      _setupClient();
    } else {
      _connect();
    }
  }

  
  void _showCreateGroupDialog() {
    String groupName = '';
    List<String> selectedMembers = [];
    
    showDialog(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Create Group'),
              content: SizedBox(
                width: 300,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      decoration: const InputDecoration(labelText: 'Group Name'),
                      onChanged: (v) => groupName = v,
                    ),
                    const SizedBox(height: 10),
                    const Text('Select Members:'),
                    Expanded(
                      child: ListView(
                        children: _contacts.map((contact) {
                          final isSelected = selectedMembers.contains(contact);
                          return CheckboxListTile(
                            title: Text(contact),
                            value: isSelected,
                            onChanged: (val) {
                              setDialogState(() {
                                if (val == true) {
                                  selectedMembers.add(contact);
                                } else {
                                  selectedMembers.remove(contact);
                                }
                              });
                            },
                          );
                        }).toList(),
                      ),
                    )
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () async {
                    if (groupName.isEmpty || selectedMembers.isEmpty) return;
                    Navigator.pop(context);
                    if (_client != null) {
                      final allMembers = [...selectedMembers, _deviceController.text];
                      final groupId = await _client!.createGroup(
                        url: 'ws://127.0.0.1:3000/ws',
                        name: groupName,
                        members: allMembers,
                      );
                      final groups = await _client!.getGroups();
                      setState(() {
                        _groups = groups;
                        _selectedContact = groupId;
                      });
                      _loadHistory(groupId);
                    }
                  },
                  child: const Text('Create'),
                ),
              ],
            );
          }
        );
      }
    );
  }

  Future<void> _initRenderers() async {
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();
  }

  @override
  void dispose() {
    _cleanupTimer?.cancel();
    _messageSub?.cancel();
    _deviceController.dispose();
    _newContactController.dispose();
    _messageController.dispose();
    _audioRecorder.dispose();
    _audioPlayer.dispose();
    _statusController.dispose();
    _scrollController.dispose();
    _endCall();
    _localRenderer.dispose();
    _remoteRenderer.dispose();
    super.dispose();
  }

  Future<void> _authenticate() async {
    final username = _deviceController.text.trim();
    final password = _passwordController.text.trim();

    if (username.isEmpty || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Username and password are required')));
      return;
    }

    setState(() => _isLoading = true);

    try {
      final endpoint = _isLogin ? '/auth/login' : '/auth/register';
      final response = await http.post(
        Uri.parse('http://127.0.0.1:3000$endpoint'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'username': username, 'password': password}),
      );

      final data = jsonDecode(response.body);
      
      if (response.statusCode == 200 && data['success'] == true) {
        if (!_isLogin) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Registered successfully! Now logging in...')));
        }
        await _connect();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(data['message'] ?? 'Authentication failed'), backgroundColor: Colors.red));
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error connecting to server: $e'), backgroundColor: Colors.red));
    } finally {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _connect() async {
    setState(() => _status = "CONNECTING...");
    try {
      final client = await ChatClient.connect(
        url: 'ws://127.0.0.1:3000/ws',
        deviceId: widget.deviceId,
        dbPath: 'app_${widget.deviceId}.db',
      );
      setState(() {
        _client = client;
        _status = "CONNECTED";
      });
      _setupClient();
    } catch (e) {
      setState(() => _status = "ERROR: $e");
    }
  }
  
  Future<void> _setupClient() async {
    final groups = await _client!.getGroups();
    setState(() {
      _groups = groups;
    });

    _messageSub = _client!.startListening().listen((ChatMessage msg) {
      if (msg.msgType == "presence") {
        setState(() {
          _presence[msg.from] = {
            'online': msg.online ?? false,
            'last_seen': msg.lastSeen,
          };
        });
      } else if (msg.msgType == "typing") {
        setState(() {
          _typing[msg.from] = msg.ciphertext == "true";
        });
      } else if (msg.msgType == "receipt") {
        if (_selectedContact != null) _loadHistory(_selectedContact!);
      } else if (msg.msgType.startsWith("webrtc")) {
        _handleWebrtcMessage(msg);
      } else if (msg.from == _selectedContact || msg.to == _selectedContact) {
        if (_selectedContact != null) {
          _loadHistory(_selectedContact!);
          if (msg.from != _deviceController.text && msg.msgType == "text") {
            _client!.sendReceipt(
              url: 'ws://127.0.0.1:3000/ws',
              targetDeviceId: msg.from,
              targetMessageId: msg.id,
              status: 2, // read
            );
          }
        }
      } else {
        if (!_contacts.contains(msg.from) && msg.from != _deviceController.text) {
          setState(() {
            _contacts.add(msg.from);
          });
        }
        if (msg.from != _deviceController.text && msg.msgType == "text") {
          _client!.sendReceipt(
            url: 'ws://127.0.0.1:3000/ws',
            targetDeviceId: msg.from,
            targetMessageId: msg.id,
            status: 1, // delivered
          );
        }
      }
    });

    _cleanupTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (_client != null) {
        _client!.cleanExpiredMessages();
        if (_selectedContact != null) {
          _loadHistory(_selectedContact!);
        }
      }
    });
    
    if (_selectedContact != null) {
      _loadHistory(_selectedContact!);
    }
  }

  // --- WebRTC Logic ---

  Future<RTCPeerConnection> _createPC(String targetId, {bool withMedia = true}) async {
    final Map<String, dynamic> configuration = {
      "iceServers": [
        {"url": "stun:stun.l.google.com:19302"},
      ]
    };
    final pc = await createPeerConnection(configuration);

    pc.onIceCandidate = (candidate) {
      if (candidate == null) return;
      if (_client != null) {
        final payload = jsonEncode({
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex
        });
        _client!.sendWebrtcSignal(
          url: 'ws://127.0.0.1:3000/ws',
          targetDeviceId: targetId,
          signalType: 'webrtc_ice',
          body: payload
        );
      }
    };

    pc.onIceConnectionState = (state) {
      print('ICE Connection State: $state');
      if (state == RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateFailed ||
          state == RTCIceConnectionState.RTCIceConnectionStateClosed) {
        _endCall();
      }
    };

    pc.onTrack = (event) {
      print('Received remote track: ${event.track.kind}');
      if (event.track.kind == 'video') {
        _remoteRenderer.srcObject = event.streams[0];
      } else if (event.track.kind == 'audio') {
        // Audio tracks are automatically played when added to the stream
        if (_remoteRenderer.srcObject == null) {
          _remoteRenderer.srcObject = event.streams[0];
        }
      }
    };

    // Set up local DataChannel (offerer usually creates it)
    RTCDataChannelInit dataChannelDict = RTCDataChannelInit()
      ..id = 1
      ..negotiated = false;
    _dataChannel = await pc.createDataChannel('board', dataChannelDict);
    _dataChannel!.onMessage = (RTCDataChannelMessage message) {
      if (!message.isBinary) return;
      if (_callRemoteId != null) {
        applyBoardUpdate(conversationId: _callRemoteId!, update: message.binary);
        _boardUpdateNotifier.value++;
      }
    };
    
    // Listen for remote DataChannel
    pc.onDataChannel = (RTCDataChannel channel) {
      if (channel.label == 'board') {
        _dataChannel = channel;
        _dataChannel!.onMessage = (RTCDataChannelMessage message) {
          if (!message.isBinary) return;
          if (_callRemoteId != null) {
            applyBoardUpdate(conversationId: _callRemoteId!, update: message.binary);
            _boardUpdateNotifier.value++;
          }
        };
      }
    };

    if (withMedia) {
      _localStream = await navigator.mediaDevices.getUserMedia({"audio": true, "video": true});
      _localRenderer.srcObject = _localStream;
      for (var track in _localStream!.getTracks()) {
        pc.addTrack(track, _localStream!);
      }
    }

    return pc;
  }

  void _toggleMic() {
    if (_localStream != null) {
      final audioTracks = _localStream!.getAudioTracks();
      if (audioTracks.isNotEmpty) {
        bool enabled = audioTracks[0].enabled;
        audioTracks[0].enabled = !enabled;
        setState(() {
          _isMicMuted = enabled;
        });
      }
    }
  }

  void _toggleVideo() {
    if (_localStream != null) {
      final videoTracks = _localStream!.getVideoTracks();
      if (videoTracks.isNotEmpty) {
        bool enabled = videoTracks[0].enabled;
        videoTracks[0].enabled = !enabled;
        setState(() {
          _isVideoMuted = enabled;
        });
      }
    }
  }

  Future<void> _toggleScreenShare() async {
    if (_isScreenSharing) {
      // Stop screen sharing and revert to camera
      if (_screenStream != null) {
        for (var track in _screenStream!.getTracks()) {
          track.stop();
        }
        _screenStream = null;
      }
      if (_pc != null && _localStream != null) {
        final senders = await _pc!.getSenders();
        try {
          final videoSender = senders.firstWhere((sender) => sender.track?.kind == 'video');
          final videoTracks = _localStream!.getVideoTracks();
          if (videoTracks.isNotEmpty) {
            await videoSender.replaceTrack(videoTracks[0]);
          }
        } catch (e) {
          print('No video sender found: $e');
        }
      }
      setState(() {
        _isScreenSharing = false;
        _localRenderer.srcObject = _localStream;
      });
    } else {
      // Start screen sharing
      try {
        final sources = await desktopCapturer.getSources(types: [SourceType.Screen]);
        if (sources.isEmpty) {
          print("No screen sources found");
          return;
        }
        final sourceId = sources.first.id;
        _screenStream = await navigator.mediaDevices.getDisplayMedia({
          'video': {
            'deviceId': {'exact': sourceId},
          },
          'audio': false,
        });
        if (_pc != null && _screenStream != null) {
          final senders = await _pc!.getSenders();
          try {
            final videoSender = senders.firstWhere((sender) => sender.track?.kind == 'video');
            final screenTracks = _screenStream!.getVideoTracks();
            if (screenTracks.isNotEmpty) {
              await videoSender.replaceTrack(screenTracks[0]);
              
              // Also update the local PIP preview to show what we're sharing
              setState(() {
                _localRenderer.srcObject = _screenStream;
                _isScreenSharing = true;
              });

              screenTracks[0].onEnded = () {
                if (_isScreenSharing) {
                  _toggleScreenShare(); // revert when stopped from system
                }
              };
            }
          } catch (e) {
            print('No video sender found for screen share: $e');
          }
        }
      } catch (e) {
        print("Screen share failed: $e");
      }
    }
  }

  void _handleWebrtcMessage(ChatMessage msg) async {
    final targetId = msg.from;
    
    if (msg.msgType == 'webrtc_offer') {
      if (_inCall) return; // Busy
      setState(() {
        _callRemoteId = targetId;
        _incomingCallOffer = msg.ciphertext; // The SDP
      });
    } else if (msg.msgType == 'webrtc_board_offer') {
      if (_pc != null) return; // If already connected, ignore
      // Automatically accept board offer without showing prompt
      _callRemoteId = targetId;
      _pc = await _createPC(targetId, withMedia: false);
      await _pc!.setRemoteDescription(RTCSessionDescription(msg.ciphertext, 'offer'));
      final answer = await _pc!.createAnswer();
      await _pc!.setLocalDescription(answer);
      _client!.sendWebrtcSignal(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: targetId,
        signalType: 'webrtc_board_answer',
        body: answer.sdp!
      );
      // Let it sync silently in the background
    } else if (msg.msgType == 'webrtc_board_answer' || msg.msgType == 'webrtc_answer') {
      if (_pc != null) {
        await _pc!.setRemoteDescription(RTCSessionDescription(msg.ciphertext, 'answer'));
        // Add queued candidates
        for (var candidate in _remoteCandidates) {
          await _pc!.addCandidate(candidate);
        }
        _remoteCandidates.clear();
      }
    } else if (msg.msgType == 'webrtc_ice') {
      final json = jsonDecode(msg.ciphertext);
      final candidate = RTCIceCandidate(
        json['candidate'],
        json['sdpMid'],
        json['sdpMLineIndex']
      );
      final remoteDesc = await _pc!.getRemoteDescription();
      if (_pc != null && remoteDesc != null) {
        await _pc!.addCandidate(candidate);
      } else {
        _remoteCandidates.add(candidate);
      }
    }
  }

  Future<void> _startCall() async {
    if (_client == null || _selectedContact == null) return;
    setState(() {
      _inCall = true;
      _callRemoteId = _selectedContact;
    });

    try {
      _pc = await _createPC(_selectedContact!);
      final offer = await _pc!.createOffer();
      await _pc!.setLocalDescription(offer);

      await _client!.sendWebrtcSignal(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: _selectedContact!,
        signalType: 'webrtc_offer',
        body: offer.sdp ?? '',
      );
    } catch (e) {
      print("Call start failed: $e");
      _endCall();
    }
  }

  Future<void> _acceptCall() async {
    if (_client == null || _callRemoteId == null || _incomingCallOffer == null) return;
    setState(() {
      _inCall = true;
    });

    try {
      _pc = await _createPC(_callRemoteId!);
      await _pc!.setRemoteDescription(RTCSessionDescription(_incomingCallOffer, 'offer'));
      
      final answer = await _pc!.createAnswer();
      await _pc!.setLocalDescription(answer);

      await _client!.sendWebrtcSignal(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: _callRemoteId!,
        signalType: 'webrtc_answer',
        body: answer.sdp ?? '',
      );

      for (var candidate in _remoteCandidates) {
        await _pc!.addCandidate(candidate);
      }
      _remoteCandidates.clear();
      
      setState(() {
        _incomingCallOffer = null;
      });
    } catch (e) {
      print("Call accept failed: $e");
      _endCall();
    }
  }

  void _declineCall() {
    setState(() {
      _incomingCallOffer = null;
      _callRemoteId = null;
    });
  }

  void _startWhiteboardSession() async {
      if (_selectedContact == null) return;
      
      if (_pc == null) {
        // Not in a call, start data-only connection
        setState(() {
          _callRemoteId = _selectedContact;
        });

        _pc = await _createPC(_selectedContact!, withMedia: false);
        final offer = await _pc!.createOffer();
        await _pc!.setLocalDescription(offer);

        _client!.sendWebrtcSignal(
          url: 'ws://127.0.0.1:3000/ws',
          targetDeviceId: _selectedContact!,
          signalType: 'webrtc_board_offer',
          body: offer.sdp!
        );
      }

      // Open standalone whiteboard screen
      initBoard(conversationId: _callRemoteId!);
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => WhiteboardScreen(
            conversationId: _callRemoteId!,
            dataChannel: _dataChannel!,
            updateNotifier: _boardUpdateNotifier,
          ),
        ),
      );
  }

  void _endCall() {
    _pc?.close();
    _pc = null;
    
    _dataChannel?.close();
    _dataChannel = null;

    _localStream?.getTracks().forEach((track) => track.stop());
    _localStream?.dispose();
    _localStream = null;
    
    _screenStream?.getTracks().forEach((track) => track.stop());
    _screenStream?.dispose();
    _screenStream = null;

    _remoteCandidates.clear();
    
    _localRenderer.srcObject = null;
    _remoteRenderer.srcObject = null;
    
    setState(() {
      _inCall = false;
      _incomingCallOffer = null;
      _callRemoteId = null;
      _isMicMuted = false;
      _isVideoMuted = false;
      _isScreenSharing = false;
    });
  }

  // --- Chat Logic ---

  Future<void> _loadHistory(String contactId) async {
    if (_client == null) return;
    try {
      final history = await _client!.getHistory(targetDeviceId: contactId);
      setState(() {
        _messages = history;
      });
      _scrollToBottom();
    } catch (e) {
      print("Failed to load history: $e");
    }
  }

  void _selectContact(String contact) {
    setState(() {
      _selectedContact = contact;
      _replyingTo = null;
    });
    _loadHistory(contact);
  }

  void _addContact() {
    final contact = _newContactController.text.trim();
    if (contact.isNotEmpty && !_contacts.contains(contact)) {
      setState(() {
        _contacts.add(contact);
        _newContactController.clear();
      });
    }
  }

  Future<void> _sendMessage() async {
    if (_client == null || _selectedContact == null) return;
    final text = _messageController.text.trim();
    if (text.isEmpty) return;

    final target = _selectedContact!;
    _messageController.clear();
    
    final replyId = _replyingTo?.id;
    setState(() {
      _replyingTo = null;
    });

    BigInt? expiresAt;
    if (_isDisappearingEnabled) {
      expiresAt = BigInt.from(DateTime.now().millisecondsSinceEpoch + (60 * 1000)); // 1 minute for testing
    }

    try {
      await _client!.sendMessage(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: target,
        plaintext: text,
        replyToId: replyId,
        expiresAt: expiresAt,
        filePath: null,
      );
      
      _loadHistory(target);
    } catch (e) {
      setState(() => _status = "SEND ERR: $e");
    }
  }

  Future<void> _sendReaction(String targetMessageId, String reaction) async {
    if (_client == null || _selectedContact == null) return;
    try {
      await _client!.sendReaction(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: _selectedContact!,
        targetMessageId: targetMessageId,
        reaction: reaction,
      );
      _loadHistory(_selectedContact!);
    } catch (e) {
      print("Reaction error: $e");
    }
  }

  Future<void> _pickAndSendFile() async {
    if (_client == null || _selectedContact == null) return;
    
    FilePickerResult? result = await FilePicker.platform.pickFiles();
    if (result != null && result.files.single.path != null) {
      String filePath = result.files.single.path!;
      final target = _selectedContact!;
      
      setState(() => _status = "Uploading file...");
      try {
        var request = http.MultipartRequest('POST', Uri.parse('http://127.0.0.1:3000/upload'));
        request.files.add(await http.MultipartFile.fromPath('file', filePath));
        var response = await request.send();
        
        if (response.statusCode == 200) {
          var respStr = await response.stream.bytesToString();
          var jsonResponse = jsonDecode(respStr);
          String url = jsonResponse['url'];
          
          await _client!.sendMessage(
            url: 'ws://127.0.0.1:3000/ws',
            targetDeviceId: target,
            plaintext: "Sent a file: ${result.files.single.name}",
            replyToId: null,
            expiresAt: null,
            filePath: url,
          );
          _loadHistory(target);
          setState(() => _status = "File sent!");
        } else {
          setState(() => _status = "Upload failed");
        }
      } catch (e) {
        setState(() => _status = "SEND ERR: $e");
      }
    }
  }

  void _showAttachmentMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Wrap(
          spacing: 24,
          runSpacing: 24,
          alignment: WrapAlignment.center,
          children: [
            _buildAttachmentOption(Icons.insert_drive_file, Colors.blue, "Document", () {
              Navigator.pop(context);
              _pickAndSendFile();
            }),
            _buildAttachmentOption(Icons.location_on, Colors.green, "Location", () {
              Navigator.pop(context);
              _sendStaticLocation();
            }),
            _buildAttachmentOption(Icons.person, Colors.orange, "Contact", () {
              Navigator.pop(context);
              _sendStaticContact();
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildAttachmentOption(IconData icon, Color color, String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(radius: 30, backgroundColor: color, child: Icon(icon, color: Colors.white, size: 28)),
          const SizedBox(height: 8),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }

  Future<void> _sendStaticLocation() async {
    if (_client == null || _selectedContact == null) return;
    try {
      await _client!.sendMessage(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: _selectedContact!,
        plaintext: "location_payload:37.7749,-122.4194",
        replyToId: null,
        expiresAt: null,
        filePath: null,
      );
      _loadHistory(_selectedContact!);
    } catch (e) {
      setState(() => _status = "Location err: $e");
    }
  }

  Future<void> _sendStaticContact() async {
    if (_client == null || _selectedContact == null) return;
    try {
      await _client!.sendMessage(
        url: 'ws://127.0.0.1:3000/ws',
        targetDeviceId: _selectedContact!,
        plaintext: "contact_payload:John Doe:+1234567890",
        replyToId: null,
        expiresAt: null,
        filePath: null,
      );
      _loadHistory(_selectedContact!);
    } catch (e) {
      setState(() => _status = "Contact err: $e");
    }
  }

  void _showStickerPicker() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => StickerPicker(
        onStickerSelected: _sendSticker,
      ),
    );
  }

  void _sendSticker(String path, bool isAsset) async {
    if (_client == null || _selectedContact == null) return;
    final target = _selectedContact!;
    try {
      if (isAsset) {
        await _client!.sendMessage(
          url: 'ws://127.0.0.1:3000/ws',
          targetDeviceId: target,
          plaintext: "sticker_asset:$path",
          replyToId: null,
          expiresAt: null,
          filePath: null,
        );
      } else {
        await _client!.sendMessage(
          url: 'ws://127.0.0.1:3000/ws',
          targetDeviceId: target,
          plaintext: "Custom Sticker",
          replyToId: null,
          expiresAt: null,
          filePath: path,
        );
      }
      _loadHistory(target);
    } catch (e) {
      setState(() => _status = "SEND ERR: $e");
    }
  }

  Future<void> _toggleVoiceRecording() async {
    if (_isRecording) {
      final path = await _audioRecorder.stop();
      setState(() { _isRecording = false; _status = "Uploading voice note..."; });
      if (path != null && _client != null && _selectedContact != null) {
        final target = _selectedContact!;
        try {
          var request = http.MultipartRequest('POST', Uri.parse('http://127.0.0.1:3000/upload'));
          request.files.add(await http.MultipartFile.fromPath('file', path));
          var response = await request.send();
          
          if (response.statusCode == 200) {
            var respStr = await response.stream.bytesToString();
            var jsonResponse = jsonDecode(respStr);
            String url = jsonResponse['url'];
            
            await _client!.sendMessage(
              url: 'ws://127.0.0.1:3000/ws',
              targetDeviceId: target,
              plaintext: "Voice message",
              replyToId: null,
              expiresAt: null,
              filePath: url,
            );
            _loadHistory(target);
            setState(() => _status = "Voice note sent!");
          } else {
            setState(() => _status = "Upload failed");
          }
        } catch (e) {
          setState(() => _status = "SEND ERR: $e");
        }
      }
    } else {
      if (await _audioRecorder.hasPermission()) {
        final dir = await getApplicationDocumentsDirectory();
        final filePath = '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
        await _audioRecorder.start(
          const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 128000, sampleRate: 44100),
          path: filePath,
        );
        setState(() { _isRecording = true; });
      }
    }
  }

  void _showReactionPicker(ChatMessage msg) {
    final emojis = ['🔥', '💀', '⚡', '☢️', '👁️'];
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF111111),
        shape: RoundedRectangleBorder(side: const BorderSide(color: Color(0xFFFF003C)), borderRadius: BorderRadius.circular(0)),
        title: const Text('SELECT REACTION', style: TextStyle(color: Color(0xFFFF003C), fontSize: 14, letterSpacing: 1.5)),
        content: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: emojis.map((e) => InkWell(
            onTap: () {
              Navigator.pop(context);
              _sendReaction(msg.id, e);
            },
            child: Text(e, style: const TextStyle(fontSize: 28)),
          )).toList(),
        ),
      ),
    );
  }

  Widget _buildMessageActions(ChatMessage msg) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          icon: const Icon(Icons.reply, size: 16, color: Colors.white54),
          onPressed: () => setState(() => _replyingTo = msg),
          tooltip: 'REPLY',
        ),
        IconButton(
          icon: const Icon(Icons.add_reaction_outlined, size: 16, color: Colors.white54),
          onPressed: () => _showReactionPicker(msg),
          tooltip: 'REACT',
        ),
      ],
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_client == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(_isLogin ? 'LOGIN' : 'REGISTER', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Theme.of(context).primaryColor)),
              const SizedBox(height: 24),
              SizedBox(
                width: 300,
                child: TextField(
                  controller: _deviceController,
                  decoration: const InputDecoration(labelText: 'Username', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: 300,
                child: TextField(
                  controller: _passwordController,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(height: 24),
              if (_isLoading)
                const CircularProgressIndicator()
              else
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).primaryColor, minimumSize: const Size(300, 50)),
                  onPressed: _authenticate,
                  child: Text(_isLogin ? 'Login' : 'Register', style: const TextStyle(color: Colors.white, fontSize: 16)),
                ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: () => setState(() => _isLogin = !_isLogin),
                child: Text(_isLogin ? 'Need an account? Register' : 'Already have an account? Login'),
              ),
            ],
          ),
        ),
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.primaryColor;
    final surface = theme.colorScheme.surface;
    final bg = theme.scaffoldBackgroundColor;
    
    return Scaffold(
      backgroundColor: bg,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isMobile = constraints.maxWidth < 800;
          
          Widget content;
          if (isMobile) {
            // Mobile Layout
            if (_selectedContact == null) {
              content = _buildMiddleColumn(theme, isDark, primary, surface, isMobile: true);
            } else {
              content = _buildChatArea(theme, isDark, primary, surface, bg, isMobile: true);
            }
          } else {
            // Desktop Layout
            content = Row(
              children: [
                _buildSidebar(theme, isDark, primary, surface),
                _buildMiddleColumn(theme, isDark, primary, surface),
                _buildChatArea(theme, isDark, primary, surface, bg, isMobile: false),
              ],
            );
          }

          return Stack(
            children: [
              content,
              if (_incomingCallOffer != null && !_inCall) _buildIncomingCallOverlay(theme),
              if (_inCall) _buildInCallOverlay(theme),
            ],
          );
        },
      ),
      bottomNavigationBar: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 800 && _selectedContact == null) {
            return BottomNavigationBar(
              currentIndex: _mobileTab,
              onTap: (index) => setState(() => _mobileTab = index),
              selectedItemColor: primary,
              unselectedItemColor: Colors.grey,
              items: const [
                BottomNavigationBarItem(icon: Icon(Icons.home), label: 'Home'),
                BottomNavigationBarItem(icon: Icon(Icons.chat_bubble), label: 'Chats'),
                BottomNavigationBarItem(icon: Icon(Icons.call), label: 'Calls'),
                BottomNavigationBarItem(icon: Icon(Icons.settings), label: 'Settings'),
              ],
            );
          }
          return const SizedBox.shrink();
        },
      ),
    );
  }

  Widget _buildSidebar(ThemeData theme, bool isDark, Color primary, Color surface) {
    return Container(
      width: 80,
      margin: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: primary,
        borderRadius: BorderRadius.circular(40),
      ),
      child: Column(
        children: [
          const SizedBox(height: 24),
          const CircleAvatar(
            backgroundColor: Colors.white24,
            child: Icon(Icons.person, color: Colors.white),
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8.0),
            child: TextField(
              controller: _statusController,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 10),
              decoration: const InputDecoration(
                hintText: 'Status...',
                hintStyle: TextStyle(color: Colors.white54),
                border: InputBorder.none,
                isDense: true,
              ),
              onSubmitted: (val) {
                if (_client != null) {
                   _client!.setContactStatus(id: _deviceController.text, status: val);
                }
              },
            ),
          ),
          const SizedBox(height: 16),
          IconButton(icon: const Icon(Icons.home, color: Colors.white), onPressed: () {}),
          const SizedBox(height: 16),
          IconButton(icon: const Icon(Icons.chat_bubble, color: Colors.white), onPressed: () {}),
          const SizedBox(height: 16),
          IconButton(icon: const Icon(Icons.notifications, color: Colors.white), onPressed: () {}),
          const Spacer(),
          IconButton(
            icon: Icon(isDark ? Icons.light_mode : Icons.dark_mode, color: Colors.white),
            onPressed: () => ThemeManager().toggleTheme(),
            tooltip: 'Toggle Theme',
          ),
          const SizedBox(height: 16),
          PopupMenuButton<Color>(
            tooltip: 'Change Color',
            icon: const Icon(Icons.palette, color: Colors.white),
            onSelected: (c) => ThemeManager().setPrimaryColor(c),
            itemBuilder: (context) {
              return ThemeManager.baseColors.map((c) => PopupMenuItem(
                value: c,
                child: Container(width: 24, height: 24, color: c),
              )).toList();
            },
          ),
          const SizedBox(height: 16),
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.white), 
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => SettingsScreen(dbPath: 'app_${_deviceController.text}.db'),
                ),
              );
            }
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildMiddleColumn(ThemeData theme, bool isDark, Color primary, Color surface, {bool isMobile = false}) {
    return Container(
      width: isMobile ? double.infinity : 300,
      margin: const EdgeInsets.only(top: 16, bottom: 16, right: 16),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 10)],
            ),
            child: const TextField(
              decoration: InputDecoration(
                icon: Icon(Icons.search, color: Colors.grey),
                hintText: 'Search',
                border: InputBorder.none,
              ),
            ),
          ),
          const SizedBox(height: 24),
          Align(alignment: Alignment.centerLeft, child: Text('Groups', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: isDark ? Colors.white : Colors.black87))),
          const SizedBox(height: 12),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(24),
              boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 10)],
            ),
            child: Material(
              color: Colors.transparent,
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _groups.length + 1,
              itemBuilder: (context, index) {
                if (index == _groups.length) {
                  return ListTile(
                    leading: CircleAvatar(backgroundColor: primary.withOpacity(0.2), child: Icon(Icons.add, color: primary)),
                    title: const Text('Create New Group', style: TextStyle(fontWeight: FontWeight.bold)),
                    onTap: _showCreateGroupDialog,
                  );
                }
                final group = _groups[index];
                final isSelected = group.$1 == _selectedContact;
                return ListTile(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  selectedTileColor: primary.withOpacity(0.1),
                  selected: isSelected,
                  leading: CircleAvatar(backgroundColor: primary.withOpacity(0.2), child: Icon(Icons.group, color: primary)),
                  title: Text(group.$2, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                  onTap: () => _selectContact(group.$1),
                );
              },
            ),
            ),
          ),
          const SizedBox(height: 24),
          Align(alignment: Alignment.centerLeft, child: Text('People', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: isDark ? Colors.white : Colors.black87))),
          const SizedBox(height: 12),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 10)],
              ),
              child: Material(
                color: Colors.transparent,
                child: ListView.builder(
                  padding: const EdgeInsets.all(8),
                  itemCount: _contacts.length + 1,
                itemBuilder: (context, index) {
                  if (index == _contacts.length) {
                    return ListTile(
                      leading: const CircleAvatar(backgroundColor: Colors.grey, child: Icon(Icons.add, color: Colors.white)),
                      title: TextField(
                        controller: _newContactController,
                        decoration: const InputDecoration(hintText: 'Add new...', border: InputBorder.none),
                        onSubmitted: (_) => _addContact(),
                      ),
                    );
                  }
                  final contact = _contacts[index];
                  final isSelected = contact == _selectedContact;
                  return ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    selectedTileColor: primary.withOpacity(0.1),
                    selected: isSelected,
                    onTap: () => _selectContact(contact),
                    leading: CircleAvatar(backgroundColor: primary.withOpacity(isSelected?1:0.2), child: Text(contact[0].toUpperCase(), style: TextStyle(color: isSelected?Colors.white:primary))),
                    title: Text(contact, style: TextStyle(fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                    trailing: const Icon(Icons.circle, size: 12, color: Colors.green),
                  );
                },
              ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChatArea(ThemeData theme, bool isDark, Color primary, Color surface, Color bg, {bool isMobile = false}) {
    if (_selectedContact == null) {
      Widget empty = Center(child: Text('Select a contact to start messaging', style: TextStyle(color: Colors.grey)));
      return isMobile ? empty : Expanded(child: empty);
    }
    
    Widget chatContainer = Container(
        margin: const EdgeInsets.only(top: 16, bottom: 16, right: 16),
        decoration: BoxDecoration(
          color: surface,
          borderRadius: BorderRadius.circular(24),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 10)],
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Row(
                children: [
                  if (isMobile)
                    IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => setState(() => _selectedContact = null),
                    ),
                  CircleAvatar(backgroundColor: primary.withOpacity(0.2), child: Text(_selectedContact![0].toUpperCase(), style: TextStyle(color: primary))),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_selectedContact!, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      if (_typing[_selectedContact] == true)
                        const Text('Typing...', style: TextStyle(color: Colors.green, fontSize: 12))
                      else if (_presence[_selectedContact]?['online'] == true)
                        const Text('Online', style: TextStyle(color: Colors.grey, fontSize: 12))
                      else if (_presence[_selectedContact]?['last_seen'] != null)
                        Text('Last seen at ${DateTime.fromMillisecondsSinceEpoch(_presence[_selectedContact]!['last_seen']).toLocal().toString().split('.')[0]}', style: const TextStyle(color: Colors.grey, fontSize: 12)),
                    ],
                  ),
                  const Spacer(),
                  IconButton(icon: const Icon(Icons.phone, color: Colors.grey), onPressed: _startCall),
                  IconButton(icon: const Icon(Icons.videocam, color: Colors.grey), onPressed: _startCall),
                  const IconButton(icon: Icon(Icons.more_vert, color: Colors.grey), onPressed: null),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.all(24),
                itemCount: _messages.length,
                itemBuilder: (context, index) {
                  final msg = _messages[index];
                  final isMe = msg.from == _deviceController.text;
                  
                  bool isGroup = _groups.any((g) => g.$1 == _selectedContact);
                  return _buildMessageBubble(msg, isMe, isGroup);
                },
              ),
            ),
            if (_replyingTo != null)
              Container(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: bg.withOpacity(0.5),
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.reply, color: Colors.grey),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Replying to ${_replyingTo!.from}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                          Text(_replyingTo!.ciphertext, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () => setState(() => _replyingTo = null),
                    ),
                  ],
                ),
              ),
            Container(
              margin: EdgeInsets.only(left: 16, right: 16, bottom: 16, top: _replyingTo != null ? 0 : 16),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: _replyingTo != null
                    ? const BorderRadius.vertical(bottom: Radius.circular(30))
                    : BorderRadius.circular(30),
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.attach_file, color: Colors.grey),
                    onPressed: _showAttachmentMenu,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: TextField(
                      controller: _messageController,
                      decoration: const InputDecoration(
                        hintText: 'Type your message here...',
                        border: InputBorder.none,
                      ),
                      onSubmitted: (_) => _sendMessage(),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.timer, color: _isDisappearingEnabled ? primary : Colors.grey),
                    onPressed: () {
                      setState(() {
                        _isDisappearingEnabled = !_isDisappearingEnabled;
                      });
                    },
                    tooltip: 'Disappearing Messages (60s)',
                  ),
                  IconButton(
                    icon: Icon(Icons.emoji_emotions_outlined, color: Colors.grey),
                    onPressed: _showStickerPicker,
                  ),
                  IconButton(
                    icon: Icon(Icons.draw, color: primary),
                    onPressed: _startWhiteboardSession,
                  ),
                  IconButton(
                    icon: Icon(_isRecording ? Icons.stop_circle : Icons.mic, color: _isRecording ? Colors.red : primary),
                    onPressed: _toggleVoiceRecording,
                  ),
                  Container(
                    decoration: BoxDecoration(color: primary, shape: BoxShape.circle),
                    child: IconButton(
                      icon: const Icon(Icons.send, color: Colors.white, size: 18),
                      onPressed: _sendMessage,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      return isMobile ? chatContainer : Expanded(child: chatContainer);
  }

  void _showMessageOptions(ChatMessage msg, bool isMe) {
    showModalBottomSheet(
      context: context,
      builder: (context) {
        return Container(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Reaction Row
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: ['👍', '❤️', '😂', '😮', '😢', '🙏'].map((emoji) {
                  return IconButton(
                    icon: Text(emoji, style: const TextStyle(fontSize: 24)),
                    onPressed: () {
                      Navigator.pop(context);
                      if (_client != null && _selectedContact != null) {
                        _client!.sendReaction(url: 'ws://127.0.0.1:3000/ws', targetDeviceId: _selectedContact!, targetMessageId: msg.id, reaction: emoji);
                      }
                    },
                  );
                }).toList(),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.reply),
                title: const Text('Reply'),
                onTap: () {
                  Navigator.pop(context);
                  setState(() {
                    _replyingTo = msg;
                  });
                },
              ),
              if (isMe)
                ListTile(
                  leading: const Icon(Icons.delete_forever, color: Colors.red),
                  title: const Text('Delete for Everyone', style: TextStyle(color: Colors.red)),
                  onTap: () {
                    Navigator.pop(context);
                    if (_client != null && _selectedContact != null) {
                      _client!.sendDeleteMessage(url: 'ws://127.0.0.1:3000/ws', targetDeviceId: _selectedContact!, targetMessageId: msg.id, forEveryone: true);
                    }
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMessageBubble(ChatMessage msg, bool isMe, bool isGroup) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.primaryColor;
    final surface = theme.colorScheme.surface;

    // Add reactions processing
    List<String> reactions = [];
    if (msg.reactions != null && msg.reactions!.isNotEmpty) {
      try {
        List<dynamic> rList = jsonDecode(msg.reactions!);
        reactions = rList.map((e) => e.toString()).toList();
      } catch (_) {}
    }

    Widget bubbleContent = Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isMe ? primary : (isDark ? const Color(0xFF3D3D3D) : const Color(0xFFF0F0F0)),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(20),
          topRight: const Radius.circular(20),
          bottomLeft: Radius.circular(isMe ? 20 : 4),
          bottomRight: Radius.circular(isMe ? 4 : 20),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!isMe && isGroup)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                msg.from,
                style: TextStyle(
                  color: primary,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ),
          if (msg.replyToId != null)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.black.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border(left: BorderSide(color: isMe ? Colors.white : primary, width: 4)),
              ),
              child: Text(
                'Replying to a message...',
                style: TextStyle(color: isMe ? Colors.white70 : Colors.black54, fontStyle: FontStyle.italic, fontSize: 12),
              ),
            ),
          (msg.ciphertext.startsWith("sticker_asset:"))
              ? Image.asset(msg.ciphertext.split(":")[1], width: 120, height: 120)
              : (msg.filePath != null && msg.filePath!.isNotEmpty)
                  ? (msg.filePath!.endsWith('.png') || msg.filePath!.endsWith('.jpg') || msg.filePath!.endsWith('.webp'))
                      ? (msg.filePath!.startsWith('http') 
                          ? Image.network(msg.filePath!, width: 150, height: 150, fit: BoxFit.cover)
                          : Image.file(File(msg.filePath!), width: 150, height: 150, fit: BoxFit.cover))
                      : (msg.filePath!.endsWith('.m4a') || msg.filePath!.endsWith('.mp3'))
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: Icon(Icons.play_arrow, color: isMe ? Colors.white : primary),
                                  onPressed: () {
                                    if (msg.filePath!.startsWith('http')) {
                                      _audioPlayer.play(UrlSource(msg.filePath!));
                                    } else {
                                      _audioPlayer.play(DeviceFileSource(msg.filePath!));
                                    }
                                  },
                                ),
                                Text("Voice Message", style: TextStyle(color: isMe ? Colors.white : (isDark ? Colors.white : Colors.black87))),
                              ],
                            )
                          : GestureDetector(
                              onTap: () async {
                                if (msg.filePath!.startsWith('http')) {
                                  if (await canLaunchUrl(Uri.parse(msg.filePath!))) {
                                    await launchUrl(Uri.parse(msg.filePath!));
                                  }
                                }
                              },
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.insert_drive_file, color: isMe ? Colors.white : primary),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      msg.ciphertext.isNotEmpty ? msg.ciphertext : "Download File",
                                      style: TextStyle(
                                        color: isMe ? Colors.white : (isDark ? Colors.white : Colors.black87),
                                        decoration: msg.filePath!.startsWith('http') ? TextDecoration.underline : TextDecoration.none,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Flexible(
                      child: msg.ciphertext.startsWith("location_payload:")
                          ? Container(
                              width: 200,
                              height: 150,
                              decoration: BoxDecoration(
                                color: Colors.grey.shade300,
                                borderRadius: BorderRadius.circular(12),
                                image: const DecorationImage(
                                  image: NetworkImage("https://maps.googleapis.com/maps/api/staticmap?center=37.7749,-122.4194&zoom=13&size=400x300&key=PLACEHOLDER"),
                                  fit: BoxFit.cover,
                                ),
                              ),
                              child: const Center(child: Icon(Icons.location_pin, color: Colors.red, size: 40)),
                            )
                          : msg.ciphertext.startsWith("contact_payload:")
                              ? Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const CircleAvatar(child: Icon(Icons.person)),
                                      const SizedBox(width: 12),
                                      Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(msg.ciphertext.split(":")[1], style: TextStyle(color: isMe ? Colors.white : Colors.black, fontWeight: FontWeight.bold)),
                                          Text(msg.ciphertext.split(":")[2], style: TextStyle(color: isMe ? Colors.white70 : Colors.black54, fontSize: 12)),
                                        ],
                                      ),
                                    ],
                                  ),
                                )
                              : Text(
                                  msg.ciphertext,
                                  style: TextStyle(
                                    color: isMe ? Colors.white : (isDark ? Colors.white : Colors.black87),
                                    fontStyle: msg.status == -1 ? FontStyle.italic : FontStyle.normal,
                                  ),
                                ),
                    ),
                    if (isMe) ...[
                      const SizedBox(width: 4),
                      Icon(
                        msg.status == -1 ? Icons.delete_outline : msg.status == 0 ? Icons.check : msg.status == 1 ? Icons.done_all : Icons.done_all,
                        size: 16,
                        color: msg.status == 2 ? Colors.blue : (isMe ? Colors.white70 : Colors.black54),
                      ),
                    ],
                  ],
                ),
        ],
      ),
    );

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () {
          _showMessageOptions(msg, isMe);
        },
        child: Column(
          crossAxisAlignment: isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (!isMe && isGroup)
              Padding(
                padding: const EdgeInsets.only(left: 12.0, bottom: 4.0),
                child: Text(
                  msg.from,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: isDark ? Colors.white54 : Colors.black54,
                  ),
                ),
              ),
            Stack(
              clipBehavior: Clip.none,
              children: [
                Dismissible(
                  key: Key(msg.id),
                  direction: DismissDirection.startToEnd,
                  confirmDismiss: (dir) async {
                    setState(() {
                      _replyingTo = msg;
                    });
                    return false;
                  },
                  background: Container(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.only(left: 16),
                    child: const Icon(Icons.reply, color: Colors.grey),
                  ),
                  child: bubbleContent,
                ),
                if (reactions.isNotEmpty)
                  Positioned(
                    bottom: -4,
                    right: isMe ? null : 16,
                    left: isMe ? 16 : null,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      decoration: BoxDecoration(
                        color: surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.withOpacity(0.2)),
                      ),
                      child: Row(
                        children: reactions.map((r) => Text(r.split(':')[1], style: const TextStyle(fontSize: 12))).toList(),
                      ),
                    ),
                  )
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIncomingCallOverlay(ThemeData theme) {
    return Container(
      color: Colors.black54,
      child: Center(
        child: Container(
          width: 300,
          padding: const EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(24),
            boxShadow: const [BoxShadow(blurRadius: 20, color: Colors.black26)],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.wifi_calling_3, size: 64, color: theme.primaryColor),
              const SizedBox(height: 24),
              Text('Incoming Call', style: TextStyle(color: theme.textTheme.bodyMedium?.color, fontSize: 18)),
              const SizedBox(height: 8),
              Text(_callRemoteId ?? 'Unknown', style: TextStyle(color: theme.primaryColor, fontSize: 24, fontWeight: FontWeight.bold)),
              const SizedBox(height: 32),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  FloatingActionButton(
                    backgroundColor: Colors.red,
                    onPressed: _declineCall,
                    child: const Icon(Icons.call_end, color: Colors.white),
                  ),
                  FloatingActionButton(
                    backgroundColor: Colors.green,
                    onPressed: _acceptCall,
                    child: const Icon(Icons.call, color: Colors.white),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInCallOverlay(ThemeData theme) {
    return Positioned.fill(
      child: Container(
        color: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(
              child: RTCVideoView(_remoteRenderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover),
            ),
            Positioned(
              bottom: 100, right: 24,
              width: 150, height: 200,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: RTCVideoView(_localRenderer, mirror: !_isScreenSharing),
              ),
            ),
            Positioned(
              bottom: 32, left: 0, right: 0,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FloatingActionButton(
                    backgroundColor: _isMicMuted ? Colors.red : Colors.white,
                    onPressed: _toggleMic,
                    child: Icon(_isMicMuted ? Icons.mic_off : Icons.mic, color: _isMicMuted ? Colors.white : Colors.black),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton(
                    backgroundColor: _isVideoMuted ? Colors.red : Colors.white,
                    onPressed: _toggleVideo,
                    child: Icon(_isVideoMuted ? Icons.videocam_off : Icons.videocam, color: _isVideoMuted ? Colors.white : Colors.black),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton(
                    backgroundColor: _isScreenSharing ? theme.primaryColor : Colors.white,
                    onPressed: _toggleScreenShare,
                    child: Icon(Icons.screen_share, color: _isScreenSharing ? Colors.white : Colors.black),
                  ),
                  const SizedBox(width: 16),
                  FloatingActionButton(
                    backgroundColor: Colors.red,
                    onPressed: _endCall,
                    child: const Icon(Icons.call_end, color: Colors.white),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

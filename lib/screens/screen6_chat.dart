import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../models/hunar_models.dart';
import '../theme/app_theme.dart';

Map<String, dynamic> _asChatMap(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  return const <String, dynamic>{};
}

class ChatScreen extends StatefulWidget {
  final String bookingId;
  final String peerName;
  final String peerRole;
  final int hourlyRate;

  const ChatScreen({
    super.key,
    this.bookingId = 'demo_booking_thread',
    required this.peerName,
    required this.peerRole,
    required this.hourlyRate,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _msgCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  bool _sending = false;
  String? _peerUid;
  late String _threadId;

  String get _currentUid =>
      FirebaseAuth.instance.currentUser?.uid ?? 'demo_customer_1';

  String get _currentSenderName {
    final user = FirebaseAuth.instance.currentUser;
    final display = (user?.displayName ?? '').trim();
    if (display.isNotEmpty) return display;
    final email = (user?.email ?? '').trim();
    if (email.contains('@')) return email.split('@').first.trim();
    return 'User';
  }

  CollectionReference<dynamic> get _messagesRef =>
      _db.collection('chats').doc(_threadId).collection('messages');

  @override
  void initState() {
    super.initState();
    _threadId = _normalizeThreadId(widget.bookingId);
    _resolvePeerAndThread();
  }

  String _pairThreadId(String uid1, String uid2) {
    final sorted = [uid1.trim(), uid2.trim()]..sort();
    return 'dm_${sorted[0]}_${sorted[1]}';
  }

  String _normalizeThreadId(String rawId) {
    final trimmed = rawId.trim();
    if (trimmed.startsWith('worker_chat_')) {
      final otherId = trimmed.replaceFirst('worker_chat_', '').trim();
      if (otherId.isNotEmpty) {
        _peerUid = otherId;
        return _pairThreadId(_currentUid, otherId);
      }
    }
    if (trimmed.startsWith('dm_')) {
      final parts = trimmed.split('_');
      if (parts.length >= 3) {
        final a = parts[1].trim();
        final b = parts.sublist(2).join('_').trim();
        if (a.isNotEmpty && b.isNotEmpty) {
          _peerUid = _currentUid == a ? b : a;
          return _pairThreadId(a, b);
        }
      }
    }
    return trimmed.isEmpty ? 'demo_booking_thread' : trimmed;
  }

  Future<void> _resolvePeerAndThread() async {
    final trimmed = widget.bookingId.trim();
    if (trimmed.isEmpty ||
        trimmed.startsWith('worker_chat_') ||
        trimmed.startsWith('dm_')) {
      return;
    }

    try {
      final bookingSnap =
          await _db.collection('bookings').doc(trimmed).get();
      if (!bookingSnap.exists) return;

      final data = _asChatMap(bookingSnap.data());
      final customerId = ((data['customerId'] as String?) ?? '').trim();
      final workerId = ((data['workerId'] as String?) ?? '').trim();

      if (customerId.isNotEmpty && workerId.isNotEmpty) {
        final otherUid = _currentUid == customerId ? workerId : customerId;
        final nextThread = _pairThreadId(customerId, workerId);
        if (!mounted) return;
        setState(() {
          _peerUid = otherUid;
          _threadId = nextThread;
        });
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String _nowTimeLabel() {
    final now = TimeOfDay.now();
    final hour12 = now.hourOfPeriod == 0 ? 12 : now.hourOfPeriod;
    final min = now.minute.toString().padLeft(2, '0');
    final period = now.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour12:$min $period';
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent + 140,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage({String? customText}) async {
    final text = (customText ?? _msgCtrl.text).trim();
    if (text.isEmpty || _sending) return;

    if (customText == null) _msgCtrl.clear();
    setState(() => _sending = true);

    try {
      final participants = <String>[
        _currentUid,
        if (_peerUid != null && _peerUid!.trim().isNotEmpty) _peerUid!.trim(),
      ].toSet().toList();

      await _db.collection('chats').doc(_threadId).set({
        'participants': participants,
        'updatedAt': FieldValue.serverTimestamp(),
        'lastMessage': text,
        'lastSenderId': _currentUid,
      }, SetOptions(merge: true));

      await _messagesRef.add({
        'senderId': _currentUid,
        'senderName': _currentSenderName,
        'text': text,
        'timeLabel': _nowTimeLabel(),
        'isRead': true,
        'createdAt': FieldValue.serverTimestamp(),
      });

      if (_peerUid != null &&
          _peerUid!.isNotEmpty &&
          _peerUid != _currentUid) {
        await _db.collection('notifications').add({
          'targetUserId': _peerUid,
          'title': 'New Message from $_currentSenderName',
          'body': text,
          'type': 'chat',
          'threadId': _threadId,
          'isRead': false,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      _scrollToBottom();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to send message: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leadingWidth: 56,
        leading: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: IconButton(
            onPressed: () => Navigator.pop(context),
            style: IconButton.styleFrom(
              side: const BorderSide(color: AppColors.border),
            ),
            icon: const Icon(Icons.arrow_back, size: 20),
          ),
        ),
        titleSpacing: 8,
        centerTitle: false,
        title: Row(
          children: [
            const CircleAvatar(
              radius: 20,
              backgroundColor: AppColors.primarySoft,
              child: Icon(Icons.person, color: AppColors.primary),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          widget.peerName,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.verified_rounded,
                        color: AppColors.success,
                        size: 16,
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      const Icon(
                        Icons.circle,
                        size: 8,
                        color: AppColors.success,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          widget.peerRole,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: AppColors.successSoft,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(
                      Icons.lock_outline,
                      size: 13,
                      color: AppColors.success,
                    ),
                    SizedBox(width: 4),
                    Text(
                      'Private',
                      style: TextStyle(
                        color: AppColors.success,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: AppColors.surface,
            child: ResponsiveContainer(
              maxWidth: 820,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Live Firestore chat · Phone kept private',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    'PKR ${widget.hourlyRate}/hr',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.primary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1, color: AppColors.border),
          Expanded(
            child: ResponsiveContainer(
              maxWidth: 820,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: StreamBuilder<QuerySnapshot<dynamic>>(
                stream: _messagesRef
                    .orderBy('createdAt', descending: false)
                    .snapshots(),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting &&
                      !snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  final docs = snapshot.data?.docs ?? [];
                  final messages = docs.map((doc) {
                    final d = _asChatMap(doc.data());
                    final senderId = ((d['senderId'] as String?) ?? '').trim();
                    return ChatMessageItem(
                      id: doc.id,
                      text: (d['text'] as String?) ?? '',
                      timeLabel: (d['timeLabel'] as String?) ?? 'Just now',
                      isMe: senderId.isNotEmpty && senderId == _currentUid,
                      isRead: (d['isRead'] as bool?) ?? true,
                    );
                  }).toList();

                  if (messages.isEmpty) {
                    return const Center(
                      child: Text(
                        'No messages yet. Send a message below to coordinate arrival time and work details.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textMuted),
                      ),
                    );
                  }

                  return ListView.builder(
                    controller: _scrollCtrl,
                    itemCount: messages.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) {
                        return Center(
                          child: Container(
                            margin: const EdgeInsets.only(bottom: 14, top: 4),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: const Text(
                              'Today',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                        );
                      }
                      return _ChatBubble(message: messages[index - 1]);
                    },
                  );
                },
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              decoration: const BoxDecoration(
                color: AppColors.surface,
                border: Border(top: BorderSide(color: AppColors.border)),
              ),
              child: ResponsiveContainer(
                maxWidth: 820,
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _msgCtrl,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _sendMessage(),
                        decoration: InputDecoration(
                          hintText: 'Type a message...',
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 11,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(
                              color: AppColors.border,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    CircleAvatar(
                      radius: 22,
                      backgroundColor: AppColors.primary,
                      child: IconButton(
                        onPressed: _sending ? null : () => _sendMessage(),
                        icon: const Icon(
                          Icons.send_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  final ChatMessageItem message;
  const _ChatBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final isMe = message.isMe;
    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.72,
        ),
        child: Column(
          crossAxisAlignment:
              isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: isMe ? AppColors.primary : AppColors.surface,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(16),
                  topRight: const Radius.circular(16),
                  bottomLeft: Radius.circular(isMe ? 16 : 4),
                  bottomRight: Radius.circular(isMe ? 4 : 16),
                ),
                border: isMe ? null : Border.all(color: AppColors.border),
              ),
              child: Text(
                message.text,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  color: isMe ? Colors.white : AppColors.textDark,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  message.timeLabel,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textMuted,
                  ),
                ),
                if (isMe && message.isRead) ...[
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.done_all_rounded,
                    size: 14,
                    color: AppColors.primary,
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
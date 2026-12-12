import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
// import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import '../models/hunar_models.dart';
import '../services/hunar_firestore_service.dart';
import '../theme/app_theme.dart';
import 'screen1_role_selection.dart';
import 'screen6_chat.dart';

Map<String, dynamic> _asWorkerMap(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  return const <String, dynamic>{};
}

class _WorkerBookingEntry {
  final WorkerJobRequest job;
  final bool completionVerified;
  final bool isPaid;
  final double? userRating;

  const _WorkerBookingEntry({
    required this.job,
    required this.completionVerified,
    required this.isPaid,
    required this.userRating,
  });

  bool get isVerifiedAndRated =>
      job.status == 'Completed' &&
      completionVerified &&
      userRating != null &&
      userRating! > 0;
}

class WorkerDashboardScreen extends StatefulWidget {
  const WorkerDashboardScreen({super.key});

  @override
  State<WorkerDashboardScreen> createState() => _WorkerDashboardScreenState();
}

class _WorkerDashboardScreenState extends State<WorkerDashboardScreen> {
  final HunarFirestoreService _service = HunarFirestoreService();
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final ImagePicker _picker = ImagePicker();

  StreamSubscription<Position>? _gpsSub;
  List<String> _activeAcceptedBookingIds = const [];
  Position? _latestPosition;

  bool _checkingRole = true;
  bool _isWorkerVerified = false;
  bool _isOnline = true;
  bool _uploadingProfilePic = false;
  Uint8List? _profileImageBytes;
  int _radiusKm = 10;
  int _navIndex = 0;

  String _workerName = 'Worker';
  String _workerEmail = '';
  String _workerCategory = 'Electrician';
  String _workerArea = 'Wah Cantt';
  int _hourlyRate = 800;
  int _experienceYears = 5;
  String _aboutMe =
      'Verified local specialist serving Wah Cantt with reliable diagnostics and clean work.';
  List<String> _skills = const [
    'Circuit Breaker Repair',
    'UPS & Inverter Setup',
    'Lighting Installation',
    'Outlet & Wiring',
  ];
  List<String> _portfolioTitles = const [
    'Panel Upgrade',
    'LED Ceiling',
    'UPS Wiring',
  ];

  // Initial zero stats; update live from Firestore bookings & ratings
  final int _completedBaseCount = 0;
  final int _acceptedBaseCount = 0;
  final int _baseEarningsPkr = 0;

  List<String> _parseCommaList(String raw, List<String> fallback) {
    final parsed = raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return parsed.isNotEmpty ? parsed : fallback;
  }

  @override
  void initState() {
    super.initState();
    _enforceWorkerOnlyAccessAndLoad();
  }

  @override
  void dispose() {
    _gpsSub?.cancel();
    super.dispose();
  }

  Future<void> _pickAndUploadProfilePicture() async {
    try {
      final XFile? file = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 600,
        maxHeight: 600,
        imageQuality: 70,
      );
      if (file == null) return;

      setState(() => _uploadingProfilePic = true);

      final Uint8List bytes = await file.readAsBytes();
      if (bytes.lengthInBytes > 750 * 1024) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Image size is too large. Choose a smaller picture.'),
            backgroundColor: AppColors.danger,
          ),
        );
        return;
      }

      final base64Image = base64Encode(bytes);
      setState(() => _profileImageBytes = bytes);

      final payload = <String, dynamic>{
        'profileImageBase64': base64Image,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      await _db
          .collection('workers')
          .doc(_workerKey)
          .set(payload, SetOptions(merge: true));

      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != null && uid.isNotEmpty) {
        await _db
            .collection('users')
            .doc(uid)
            .set(payload, SetOptions(merge: true));
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Profile picture updated!'),
          backgroundColor: AppColors.success,
        ),
      );
    } on MissingPluginException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Stop the app completely and run "flutter pub get" then "flutter run".',
          ),
          backgroundColor: AppColors.danger,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to upload picture: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    } finally {
      if (mounted) setState(() => _uploadingProfilePic = false);
    }
  }

  Widget _buildProfileAvatarWithPlus({
    required double radius,
    required IconData fallbackIcon,
    required double iconSize,
  }) {
    return GestureDetector(
      onTap: _uploadingProfilePic ? null : _pickAndUploadProfilePicture,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          CircleAvatar(
            radius: radius,
            backgroundColor: AppColors.primarySoft,
            backgroundImage:
                _profileImageBytes != null ? MemoryImage(_profileImageBytes!) : null,
            child: _profileImageBytes == null
                ? Icon(
                    fallbackIcon,
                    size: iconSize,
                    color: AppColors.primary,
                  )
                : null,
          ),
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: radius >= 40 ? 30 : 22,
              height: radius >= 40 ? 30 : 22,
              decoration: BoxDecoration(
                color: AppColors.primary,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: _uploadingProfilePic
                  ? const Padding(
                      padding: EdgeInsets.all(5),
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Icon(
                      Icons.add,
                      color: Colors.white,
                      size: radius >= 40 ? 18 : 14,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _ensureLocationPermission() async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return false;

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      return permission == LocationPermission.always ||
          permission == LocationPermission.whileInUse;
    } catch (_) {
      return false;
    }
  }

  double _distanceMeters(
      double lat1, double lng1, double lat2, double lng2) {
    const earthRadiusMeters = 6371000.0;
    final dLat = (lat2 - lat1) * (math.pi / 180.0);
    final dLng = (lng2 - lng1) * (math.pi / 180.0);
    final rLat1 = lat1 * (math.pi / 180.0);
    final rLat2 = lat2 * (math.pi / 180.0);

    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(rLat1) *
            math.cos(rLat2) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
    return earthRadiusMeters * c;
  }

  Future<void> _pushPositionToBookings(Position pos) async {
    _latestPosition = pos;
    if (_activeAcceptedBookingIds.isEmpty) return;

    for (final bookingId in _activeAcceptedBookingIds) {
      try {
        final docRef = _db.collection('bookings').doc(bookingId);
        final snap = await docRef.get();
        if (!snap.exists) continue;
        final d = _asWorkerMap(snap.data());
        if ((d['status'] as String?) != 'Accepted') continue;

        final custLat = (d['customerLat'] as num?)?.toDouble();
        final custLng = (d['customerLng'] as num?)?.toDouble();
        final arrived = (custLat != null && custLng != null)
            ? _distanceMeters(pos.latitude, pos.longitude, custLat, custLng) <=
                150
            : false;

        await docRef.update({
          'workerLat': pos.latitude,
          'workerLng': pos.longitude,
          'workerArrived': arrived,
          'workerLiveArea': arrived
              ? 'Arrived at Customer Location'
              : 'On the way from $_workerArea',
          'locationUpdatedAt': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }

    try {
      await _db.collection('workers').doc(_workerKey).set({
        'lat': pos.latitude,
        'lng': pos.longitude,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  void _syncLiveLocationTracking(List<WorkerJobRequest> jobs) {
    final acceptedIds =
        jobs.where((j) => j.status == 'Accepted').map((j) => j.id).toList();
    _activeAcceptedBookingIds = acceptedIds;

    if (acceptedIds.isEmpty) {
      _gpsSub?.cancel();
      _gpsSub = null;
      return;
    }

    if (_gpsSub != null) return;

    Future<void>(() async {
      final allowed = await _ensureLocationPermission();
      if (!allowed || !mounted || _activeAcceptedBookingIds.isEmpty) return;

      try {
        final initialPos = await Geolocator.getCurrentPosition();
        await _pushPositionToBookings(initialPos);
      } catch (_) {}

      const settings = LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 15,
      );

      _gpsSub = Geolocator.getPositionStream(locationSettings: settings).listen(
        (pos) => _pushPositionToBookings(pos),
        onError: (_) {},
      );
    });
  }

  Future<void> _kickOutNonWorker(String message) async {
    if (mounted) {
      setState(() {
        _isWorkerVerified = false;
        _checkingRole = true;
      });
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.danger,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const RoleSelectionScreen()),
        (_) => false,
      );
    });
  }

  Future<void> _enforceWorkerOnlyAccessAndLoad() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.uid.isEmpty) {
      await _kickOutNonWorker('Please log in as a Worker first.');
      return;
    }

    try {
      final userSnap = await _db.collection('users').doc(user.uid).get();
      final userData = _asWorkerMap(userSnap.data());
      final role = ((userData['role']) ?? '').toString().trim().toLowerCase();

      if (userData['isBlocked'] == true) {
        await _kickOutNonWorker('This account has been blocked.');
        return;
      }

      if (role != 'worker') {
        await _kickOutNonWorker(
          'Customer account cannot open Worker Dashboard. Use Customer view.',
        );
        return;
      }

      final workerSnap = await _db.collection('workers').doc(user.uid).get();
      final merged = <String, dynamic>{
        ...userData,
        ..._asWorkerMap(workerSnap.data()),
      };

      final savedCat = ((merged['category'] as String?) ?? '').trim();
      final savedName = ((merged['name'] as String?) ?? '').trim();
      final savedEmail =
          ((merged['email'] as String?) ?? (user.email ?? '')).trim();
      final rawArea = ((merged['area'] as String?) ?? '').trim();
      final savedAbout =
          ((merged['about'] as String?) ?? (merged['bio'] as String?) ?? '')
              .trim();
      final savedRate = (merged['hourlyRate'] as num?)?.toInt();
      final savedRadius = (merged['radiusKm'] as num?)?.toInt();
      final savedExp = (merged['experienceYears'] as num?)?.toInt();
      final savedOnline = merged['isOnline'] as bool?;
      final savedPicBase64 =
          ((merged['profileImageBase64'] as String?) ?? '').trim();

      Uint8List? loadedBytes;
      if (savedPicBase64.isNotEmpty) {
        try {
          loadedBytes = base64Decode(savedPicBase64);
        } catch (_) {}
      }

      final rawSkills = merged['skills'];
      final parsedSkills = rawSkills is List
          ? rawSkills
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList()
          : const <String>[];

      final rawPortfolio = merged['portfolioTitles'];
      final parsedPortfolio = rawPortfolio is List
          ? rawPortfolio
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList()
          : const <String>[];

      if (!mounted) return;
      setState(() {
        if (savedCat.isNotEmpty) _workerCategory = savedCat;
        if (savedName.isNotEmpty) _workerName = savedName;
        _workerEmail = savedEmail;
        if (rawArea.isNotEmpty) {
          _workerArea = rawArea.replaceAll(', Pakistan', '').trim();
        }
        if (savedAbout.isNotEmpty) _aboutMe = savedAbout;
        if (savedRate != null && savedRate >= 200) _hourlyRate = savedRate;
        if (savedRadius != null && savedRadius >= 1) _radiusKm = savedRadius;
        if (savedExp != null && savedExp >= 0) _experienceYears = savedExp;
        if (savedOnline != null) _isOnline = savedOnline;
        if (loadedBytes != null) _profileImageBytes = loadedBytes;
        if (parsedSkills.isNotEmpty) _skills = parsedSkills;
        if (parsedPortfolio.isNotEmpty) _portfolioTitles = parsedPortfolio;
        _isWorkerVerified = true;
        _checkingRole = false;
      });
    } catch (_) {
      await _kickOutNonWorker('Could not verify Worker account.');
    }
  }

  String get _workerKey {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid != null && uid.isNotEmpty) return uid;
    return 'worker_account';
  }

  bool _isNotificationForThisWorker(QueryDocumentSnapshot<dynamic> doc) {
    final data = _asWorkerMap(doc.data());
    final targetId =
        ((data['targetUserId'] as String?) ?? '').trim().toLowerCase();
    final targetName =
        ((data['workerName'] as String?) ?? '').trim().toLowerCase();
    final currentName = _workerName.trim().toLowerCase();
    final workerKeyLower = _workerKey.trim().toLowerCase();

    if (targetId == workerKeyLower) return true;
    if (targetName.isNotEmpty &&
        currentName.isNotEmpty &&
        targetName == currentName) {
      return true;
    }
    return false;
  }

  Widget _buildNotificationBellButton() {
    return StreamBuilder<QuerySnapshot<dynamic>>(
      stream: _db.collection('notifications').snapshots(),
      builder: (context, snap) {
        final allDocs = snap.data?.docs ?? const [];
        final myDocs = allDocs.where(_isNotificationForThisWorker).toList();
        final unreadCount = myDocs
            .where((d) => _asWorkerMap(d.data())['isRead'] != true)
            .length;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            IconButton(
              onPressed: _openNotificationsSheet,
              style: IconButton.styleFrom(
                backgroundColor: AppColors.primarySoft,
              ),
              icon: const Icon(
                Icons.notifications_none_rounded,
                color: AppColors.primary,
              ),
            ),
            if (unreadCount > 0)
              Positioned(
                right: -2,
                top: -2,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: const BoxDecoration(
                    color: AppColors.danger,
                    shape: BoxShape.circle,
                  ),
                  constraints: const BoxConstraints(
                    minWidth: 19,
                    minHeight: 19,
                  ),
                  child: Center(
                    child: Text(
                      '$unreadCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        height: 1.0,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Stream<QuerySnapshot<dynamic>> _watchWorkerBookings() {
    return _db.collection('bookings').snapshots();
  }

  List<_WorkerBookingEntry> _mapBookingEntriesForWorker(
    QuerySnapshot<dynamic>? snap,
  ) {
    final docs = snap?.docs ?? [];
    final entries = <_WorkerBookingEntry>[];

    for (final doc in docs) {
      final d = _asWorkerMap(doc.data());
      final docWorkerId = ((d['workerId'] as String?) ?? '').trim();
      final docWorkerName =
          ((d['workerName'] as String?) ?? '').trim().toLowerCase();
      final matchesWorker = docWorkerId == _workerKey ||
          (docWorkerName.isNotEmpty &&
              docWorkerName == _workerName.trim().toLowerCase());
      if (!matchesWorker) continue;

      final status = ((d['status'] as String?) ?? 'Pending').trim();
      if (status == 'Cancelled' || status == 'DeletedByCustomer') continue;

      final dateStr = (d['date'] as String?) ?? 'Dec 10';
      final timeStr = (d['time'] as String?) ?? '10:30 AM';
      final areaStr = (d['address'] as String?) ?? _workerArea;
      final completionVerified = d['completionVerified'] == true;
      final isPaid = d['isPaid'] == true;
      final rawRating = (d['userRating'] as num?)?.toDouble();

      entries.add(
        _WorkerBookingEntry(
          job: WorkerJobRequest(
            id: doc.id,
            customerName: (d['customerName'] as String?) ?? 'Customer',
            serviceTitle: (d['service'] as String?) ??
                (d['category'] as String?) ??
                'Service',
            scheduleText: '$dateStr · $timeStr',
            locationText: areaStr,
            description:
                (d['description'] as String?) ?? 'Service booking request.',
            amountPkr: ((d['estimatedTotalPkr'] as num?) ?? _hourlyRate).toInt(),
            status: status,
          ),
          completionVerified: completionVerified,
          isPaid: isPaid,
          userRating: rawRating,
        ),
      );
    }

    return entries;
  }

  String _formatPkr(int value) {
    final s = value.toString();
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return 'PKR ${buf.toString()}';
  }

  Future<void> _toggleOnlineStatus() async {
    final nextOnline = !_isOnline;
    setState(() => _isOnline = nextOnline);
    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      final payload = {
        'name': _workerName,
        'category': _workerCategory,
        'area': '$_workerArea, Pakistan',
        'hourlyRate': _hourlyRate,
        'experienceYears': _experienceYears,
        'about': _aboutMe,
        'skills': _skills,
        'portfolioTitles': _portfolioTitles,
        'isOnline': nextOnline,
        'isAvailable': nextOnline,
        'radiusKm': _radiusKm,
        'updatedAt': FieldValue.serverTimestamp(),
      };
      await _db
          .collection('workers')
          .doc(_workerKey)
          .set(payload, SetOptions(merge: true));
      if (uid != null && uid.isNotEmpty) {
        await _db.collection('users').doc(uid).set({
          'name': _workerName,
          'category': _workerCategory,
          'role': 'worker',
          'isOnline': nextOnline,
          'isAvailable': nextOnline,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      }
    } catch (_) {}
  }

  Future<void> _updateJobStatus(WorkerJobRequest req, String newStatus) async {
    try {
      final docRef = _db.collection('bookings').doc(req.id);
      final bookingSnap = await docRef.get();
      if (!bookingSnap.exists) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This booking was already deleted by the customer.'),
          ),
        );
        return;
      }

      final bookingData = _asWorkerMap(bookingSnap.data());
      final customerId =
          ((bookingData['customerId'] as String?) ?? '').trim();

      if (newStatus == 'Completed') {
        await docRef.update({
          'status': 'CompletionPending',
          'completionVerified': false,
          'completionRequestedAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        await _service.createNotification(
          targetUserId:
              customerId.isNotEmpty ? customerId : _service.currentUserId,
          title: 'Verify Task Completion',
          body:
              'Have worker completed the task? $_workerName marked ${req.serviceTitle} as completed. Please confirm Yes or No.',
          type: 'completion_verification',
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Completion verification sent to ${req.customerName}.',
            ),
          ),
        );
        return;
      }

      final Map<String, dynamic> statusPayload = {
        'status': newStatus,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      if (newStatus == 'Accepted') {
        final allowed = await _ensureLocationPermission();
        Position? currentPos = _latestPosition;
        if (allowed && currentPos == null) {
          try {
            currentPos = await Geolocator.getCurrentPosition();
            _latestPosition = currentPos;
          } catch (_) {}
        }

        if (currentPos != null) {
          statusPayload['workerLat'] = currentPos.latitude;
          statusPayload['workerLng'] = currentPos.longitude;
        }
        statusPayload['workerArrived'] = false;
        statusPayload['workerLiveArea'] = 'On the way from $_workerArea';
      }

      await docRef.update(statusPayload);
      await _service.createNotification(
        targetUserId:
            customerId.isNotEmpty ? customerId : _service.currentUserId,
        title: 'Booking $newStatus',
        body: newStatus == 'Accepted'
            ? '$_workerName accepted ${req.serviceTitle}. Live tracking & ETA are active.'
            : '$_workerName marked ${req.serviceTitle} as $newStatus.',
        type: 'booking',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text('Booking from ${req.customerName} -> $newStatus')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update status: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    }
  }

  Future<void> _openEditProfileDialog() async {
    final nameCtrl = TextEditingController(text: _workerName);
    final areaCtrl = TextEditingController(text: _workerArea);
    final rateCtrl = TextEditingController(text: _hourlyRate.toString());
    final radiusCtrl = TextEditingController(text: _radiusKm.toString());
    final expCtrl = TextEditingController(text: _experienceYears.toString());
    final aboutCtrl = TextEditingController(text: _aboutMe);
    final skillsCtrl = TextEditingController(text: _skills.join(', '));
    final portfolioCtrl =
        TextEditingController(text: _portfolioTitles.join(', '));

    const tradeOptions = [
      'Electrician',
      'Plumber',
      'Carpenter',
      'AC Technician',
      'Tutor',
      'Painter',
    ];
    String selectedCategory =
        tradeOptions.contains(_workerCategory) ? _workerCategory : 'Electrician';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Edit Worker Profile'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Full Name'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: selectedCategory,
                  decoration: const InputDecoration(
                    labelText: 'Primary Trade (Category)',
                  ),
                  items: tradeOptions
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => selectedCategory = v);
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: areaCtrl,
                  decoration: const InputDecoration(labelText: 'Area / City'),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: rateCtrl,
                        keyboardType: TextInputType.number,
                        decoration:
                            const InputDecoration(labelText: 'Hourly Rate (PKR)'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: expCtrl,
                        keyboardType: TextInputType.number,
                        decoration:
                            const InputDecoration(labelText: 'Experience (Yrs)'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: radiusCtrl,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Service Radius (km)'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: aboutCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'About Me',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: skillsCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Skills & Services (comma separated)',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: portfolioCtrl,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Previous Work / Portfolio (comma separated)',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(minimumSize: const Size(110, 40)),
              onPressed: () async {
                final newName = nameCtrl.text.trim().isEmpty
                    ? _workerName
                    : nameCtrl.text.trim();
                final newArea = areaCtrl.text.trim().isEmpty
                    ? _workerArea
                    : areaCtrl.text.trim();
                final newRate =
                    int.tryParse(rateCtrl.text.trim()) ?? _hourlyRate;
                final newRadius =
                    int.tryParse(radiusCtrl.text.trim()) ?? _radiusKm;
                final newExp =
                    int.tryParse(expCtrl.text.trim()) ?? _experienceYears;
                final newAbout = aboutCtrl.text.trim().isEmpty
                    ? _aboutMe
                    : aboutCtrl.text.trim();
                final newSkills = _parseCommaList(skillsCtrl.text, _skills);
                final newPortfolio =
                    _parseCommaList(portfolioCtrl.text, _portfolioTitles);

                final resolvedRate = newRate < 200 ? 800 : newRate;
                final resolvedRadius = newRadius < 1 ? 10 : newRadius;
                final resolvedExp = newExp < 0 ? 1 : newExp;

                setState(() {
                  _workerName = newName;
                  _workerCategory = selectedCategory;
                  _workerArea = newArea;
                  _hourlyRate = resolvedRate;
                  _radiusKm = resolvedRadius;
                  _experienceYears = resolvedExp;
                  _aboutMe = newAbout;
                  _skills = newSkills;
                  _portfolioTitles = newPortfolio;
                });

                try {
                  final user = FirebaseAuth.instance.currentUser;
                  final profilePayload = {
                    'uid': _workerKey,
                    'email': (user?.email ?? '').toLowerCase(),
                    'name': _workerName,
                    'role': 'worker',
                    'category': _workerCategory,
                    'area': '$_workerArea, Pakistan',
                    'hourlyRate': _hourlyRate,
                    'experienceYears': _experienceYears,
                    'radiusKm': _radiusKm,
                    'about': _aboutMe,
                    'skills': _skills,
                    'portfolioTitles': _portfolioTitles,
                    'isOnline': _isOnline,
                    'isAvailable': _isOnline,
                    'updatedAt': FieldValue.serverTimestamp(),
                  };

                  await _db
                      .collection('workers')
                      .doc(_workerKey)
                      .set(profilePayload, SetOptions(merge: true));

                  if (user != null && user.uid.isNotEmpty) {
                    await _db
                        .collection('users')
                        .doc(user.uid)
                        .set(profilePayload, SetOptions(merge: true));
                  }
                } catch (_) {}

                if (ctx.mounted) Navigator.pop(ctx);
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Saved profile & category "$_workerCategory"',
                    ),
                  ),
                );
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  void _openNotificationsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: StreamBuilder<QuerySnapshot<dynamic>>(
          stream: _db.collection('notifications').snapshots(),
          builder: (context, snap) {
            final allDocs = snap.data?.docs ?? const [];
            final docs = allDocs.where(_isNotificationForThisWorker).toList();

            return Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Worker Notifications',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (docs.isNotEmpty)
                        TextButton(
                          onPressed: () async {
                            final batch = _db.batch();
                            for (final d in docs) {
                              batch.delete(d.reference);
                            }
                            await batch.commit();
                          },
                          child: const Text('Mark all read'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (docs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(
                          'No recent alerts.',
                          style: TextStyle(color: AppColors.textMuted),
                        ),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 0.55,
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: docs.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, i) {
                          final data = _asWorkerMap(docs[i].data());
                          final unread = data['isRead'] != true;
                          final type = (data['type'] as String?) ?? '';
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              backgroundColor: type == 'booking_cancelled'
                                  ? AppColors.danger.withValues(alpha: 0.12)
                                  : unread
                                      ? AppColors.primarySoft
                                      : AppColors.primaryTint,
                              child: Icon(
                                type == 'chat'
                                    ? Icons.chat_bubble_outline
                                    : type == 'booking_cancelled'
                                        ? Icons.cancel_outlined
                                        : Icons.notifications_active_outlined,
                                color: type == 'booking_cancelled'
                                    ? AppColors.danger
                                    : unread
                                        ? AppColors.primary
                                        : AppColors.textMuted,
                              ),
                            ),
                            title: Text(
                              (data['title'] as String?) ?? 'Update',
                              style: TextStyle(
                                fontWeight:
                                    unread ? FontWeight.w800 : FontWeight.w600,
                              ),
                            ),
                            subtitle: Text((data['body'] as String?) ?? ''),
                            trailing: IconButton(
                              icon: const Icon(
                                Icons.delete_outline,
                                color: AppColors.danger,
                                size: 20,
                              ),
                              onPressed: () => docs[i].reference.delete(),
                            ),
                            onTap: () {
                              docs[i].reference.update({'isRead': true});
                              if (type == 'chat') {
                                final threadId =
                                    ((data['threadId'] as String?) ?? '').trim();
                                final rawTitle =
                                    ((data['title'] as String?) ?? 'Customer');
                                final senderName = rawTitle
                                    .replaceFirst('New Message from ', '')
                                    .trim();
                                if (threadId.isNotEmpty) {
                                  Navigator.pop(ctx);
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => ChatScreen(
                                        bookingId: threadId,
                                        peerName: senderName.isEmpty
                                            ? 'Customer'
                                            : senderName,
                                        peerRole: 'Customer',
                                        hourlyRate: _hourlyRate,
                                      ),
                                    ),
                                  );
                                }
                              }
                            },
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _signOut() async {
    await _gpsSub?.cancel();
    await FirebaseAuth.instance.signOut();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (_) => const RoleSelectionScreen()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingRole || !_isWorkerVerified) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      body: SafeArea(
        child: StreamBuilder<QuerySnapshot<dynamic>>(
          stream: _watchWorkerBookings(),
          builder: (context, snap) {
            final entries = _mapBookingEntriesForWorker(snap.data);
            final allJobs = entries.map((e) => e.job).toList();
            _syncLiveLocationTracking(allJobs);

            final pending =
                allJobs.where((j) => j.status == 'Pending').toList();
            final acceptedOrCompleted = allJobs
                .where((j) =>
                    j.status == 'Accepted' ||
                    j.status == 'CompletionPending' ||
                    j.status == 'Completed')
                .toList();

            // Earning sirf tab update hogi jab customer Yes karke rating de
            final ratedCompletedEntries =
                entries.where((e) => e.isVerifiedAndRated).toList();
            final completedEarnings = ratedCompletedEntries.fold<int>(
              0,
              (sum, e) => sum + e.job.amountPkr,
            );

            final allRatings = entries
                .map((e) => e.userRating)
                .whereType<double>()
                .where((r) => r > 0)
                .toList();
            final avgRating = allRatings.isEmpty
                ? 0.0
                : allRatings.reduce((a, b) => a + b) / allRatings.length;

            final acceptedCount = _acceptedBaseCount +
                acceptedOrCompleted
                    .where((j) =>
                        j.status == 'Accepted' ||
                        j.status == 'CompletionPending')
                    .length;
            final completedCount = _completedBaseCount +
                acceptedOrCompleted
                    .where((j) => j.status == 'Completed')
                    .length;

            return SingleChildScrollView(
              child: ResponsiveContainer(
                maxWidth: 1020,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                child: _buildNavContent(
                  context,
                  pending: pending,
                  activeAndDone: acceptedOrCompleted,
                  entries: entries,
                  allJobs: allJobs,
                  acceptedCount: acceptedCount,
                  completedCount: completedCount,
                  totalEarnings: _baseEarningsPkr + completedEarnings,
                  averageRating: avgRating,
                  ratingsCount: allRatings.length,
                ),
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _navIndex,
        onTap: (i) => setState(() => _navIndex = i),
        selectedItemColor: AppColors.primary,
        unselectedItemColor: AppColors.textMuted,
        type: BottomNavigationBarType.fixed,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.grid_view_rounded),
            label: 'Dashboard',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.work_outline),
            label: 'Jobs',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.payments_outlined),
            label: 'Earnings',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            label: 'Profile',
          ),
        ],
      ),
    );
  }

  Widget _buildNavContent(
    BuildContext context, {
    required List<WorkerJobRequest> pending,
    required List<WorkerJobRequest> activeAndDone,
    required List<_WorkerBookingEntry> entries,
    required List<WorkerJobRequest> allJobs,
    required int acceptedCount,
    required int completedCount,
    required int totalEarnings,
    required double averageRating,
    required int ratingsCount,
  }) {
    if (_navIndex == 1) {
      return _buildJobsTab(context, entries);
    }
    if (_navIndex == 2) {
      return _buildEarningsTab(totalEarnings, activeAndDone);
    }
    if (_navIndex == 3) {
      return _buildProfileTab(
        context,
        entries: entries,
        completedCount: completedCount,
        totalEarnings: totalEarnings,
        averageRating: averageRating,
        ratingsCount: ratingsCount,
      );
    }
    return _buildDashboardTab(
      context,
      pending: pending,
      entries: entries,
      acceptedCount: acceptedCount,
      completedCount: completedCount,
      totalEarnings: totalEarnings,
      averageRating: averageRating,
    );
  }

  Widget _buildDashboardTab(
    BuildContext context, {
    required List<WorkerJobRequest> pending,
    required List<_WorkerBookingEntry> entries,
    required int acceptedCount,
    required int completedCount,
    required int totalEarnings,
    required double averageRating,
  }) {
    final width = MediaQuery.of(context).size.width;
    final kpiCols = width >= 720 ? 4 : 2;
    final activeAndDoneEntries = entries
        .where((e) =>
            e.job.status == 'Accepted' ||
            e.job.status == 'CompletionPending' ||
            e.job.status == 'Completed')
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _buildProfileAvatarWithPlus(
              radius: 24,
              fallbackIcon: Icons.person,
              iconSize: 28,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          '$_workerCategory · $_workerArea',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textMuted,
                            fontWeight: FontWeight.w500,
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
                  Text(
                    'Salam, $_workerName!',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textDark,
                    ),
                  ),
                ],
              ),
            ),
            _buildNotificationBellButton(),
          ],
        ),
        const SizedBox(height: 14),
        InkWell(
          onTap: _toggleOnlineStatus,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.circle,
                  size: 10,
                  color: _isOnline ? AppColors.success : AppColors.textMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _isOnline
                        ? 'Online · $_radiusKm km Service Radius · PKR $_hourlyRate/hr'
                        : 'Offline · Tap to go Online',
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _isOnline
                        ? AppColors.successSoft
                        : AppColors.primarySoft,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _isOnline ? 'Active' : 'Paused',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: _isOnline ? AppColors.success : AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Profile Completion · 85%',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _openEditProfileDialog,
                    style: TextButton.styleFrom(
                      backgroundColor: AppColors.primarySoft,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 14),
                    label: const Text(
                      'Edit Profile',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: const LinearProgressIndicator(
                  value: 0.85,
                  minHeight: 7,
                  backgroundColor: AppColors.primarySoft,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    AppColors.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        GridView.count(
          crossAxisCount: kpiCols,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: width >= 720 ? 1.55 : 1.75,
          children: [
            _KpiCard(
              title: 'Pending Requests',
              value: '${pending.length}',
              valueColor: AppColors.primary,
            ),
            _KpiCard(
              title: 'Accepted / Done',
              value: '$acceptedCount / $completedCount',
              valueColor: AppColors.textDark,
            ),
            _KpiCard(
              title: 'Total Earnings',
              value: _formatPkr(totalEarnings),
              valueColor: AppColors.textDark,
            ),
            _KpiCard(
              title: 'Average Rating',
              value: '★ ${averageRating.toStringAsFixed(1)}',
              valueColor: AppColors.textDark,
              starPrefix: true,
            ),
          ],
        ),
        const SizedBox(height: 20),
        const Text(
          'Pending Booking Requests',
          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        if (pending.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: const Text(
              'No pending booking requests right now. New bookings from customers appear here live.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted),
            ),
          )
        else
          ...pending.map((req) => _buildPendingCard(context, req)),
        const SizedBox(height: 14),
        const Text(
          'Accepted & Completed Jobs',
          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        if (activeAndDoneEntries.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: const Text(
              'Accept a pending request above to start a job and chat with the customer.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted),
            ),
          )
        else
          ...activeAndDoneEntries
              .map((entry) => _buildJobRow(context, entry)),
      ],
    );
  }

  Widget _buildPendingCard(BuildContext context, WorkerJobRequest req) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const CircleAvatar(
                radius: 22,
                backgroundColor: AppColors.primarySoft,
                child: Icon(Icons.person, color: AppColors.primary),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      req.customerName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      '${req.serviceTitle} · ${req.scheduleText}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                    Text(
                      req.locationText,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Text(
                _formatPkr(req.amountPkr),
                style: const TextStyle(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.primaryTint,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(req.description, style: const TextStyle(fontSize: 13)),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _updateJobStatus(req, 'Rejected'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                  ),
                  icon: const Icon(Icons.close, size: 18),
                  label: const Text('Reject'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: () => _updateJobStatus(req, 'Accepted'),
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('Accept'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildJobRow(BuildContext context, _WorkerBookingEntry entry) {
    final job = entry.job;
    final isCompleted = job.status == 'Completed';
    final isPendingVerify = job.status == 'CompletionPending';
    final isAccepted = job.status == 'Accepted';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${isPendingVerify ? 'Pending Customer Verify' : job.status} · ${job.customerName}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14.5,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${job.serviceTitle} · ${job.scheduleText} · ${_formatPkr(job.amountPkr)}',
                  style:
                      const TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ChatScreen(
                    bookingId: job.id,
                    peerName: job.customerName,
                    peerRole: 'Customer · ${job.locationText}',
                    hourlyRate: _hourlyRate,
                  ),
                ),
              );
            },
            child: const Text('Chat'),
          ),
          if (!isCompleted) ...[
            if (isAccepted)
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(86, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () => _updateJobStatus(job, 'Completed'),
                child: const Text('Complete', style: TextStyle(fontSize: 12)),
              )
            else if (isPendingVerify)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.warningSoft,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  'Awaiting Yes/No',
                  style: TextStyle(
                    color: AppColors.warning,
                    fontWeight: FontWeight.w700,
                    fontSize: 11.5,
                  ),
                ),
              ),
          ] else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.successSoft,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                entry.isPaid ? 'Paid' : 'Completed',
                style: const TextStyle(
                  color: AppColors.success,
                  fontWeight: FontWeight.w700,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildJobsTab(
    BuildContext context,
    List<_WorkerBookingEntry> entries,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'All Assigned Jobs',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        if (entries.isEmpty)
          const Text(
            'No booking records found yet.',
            style: TextStyle(color: AppColors.textMuted),
          )
        else
          ...entries.map((e) => _buildJobRow(context, e)),
      ],
    );
  }

  Widget _buildEarningsTab(
    int totalEarnings,
    List<WorkerJobRequest> activeAndDone,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Earnings Summary',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppColors.primarySoft,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Total Recorded Cash Earnings (Verified & Rated)',
                style: TextStyle(color: AppColors.textMuted),
              ),
              const SizedBox(height: 6),
              Text(
                _formatPkr(totalEarnings),
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        ...activeAndDone.map(
          (j) => ListTile(
            tileColor: AppColors.surface,
            title: Text('${j.serviceTitle} — ${j.customerName}'),
            subtitle: Text('${j.status} · ${j.scheduleText}'),
            trailing: Text(
              _formatPkr(j.amountPkr),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProfileTab(
    BuildContext context, {
    required List<_WorkerBookingEntry> entries,
    required int completedCount,
    required int totalEarnings,
    required double averageRating,
    required int ratingsCount,
  }) {
    final displayEmail = _workerEmail.isNotEmpty
        ? _workerEmail
        : (_service.currentUserEmail.isNotEmpty
            ? _service.currentUserEmail
            : 'Worker Account');

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const SizedBox(width: 40),
                  const Text(
                    'Worker Profile',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                  ),
                  _buildNotificationBellButton(),
                ],
              ),
              const SizedBox(height: 18),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 24,
                ),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _buildProfileAvatarWithPlus(
                      radius: 44,
                      fallbackIcon: Icons.engineering_rounded,
                      iconSize: 44,
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            _workerName,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textDark,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(
                          Icons.verified_rounded,
                          color: AppColors.success,
                          size: 18,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      displayEmail,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Divider(color: AppColors.border),
                    const SizedBox(height: 12),
                    Text(
                      '$_workerCategory · $_workerArea · $_experienceYears Yrs Exp',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Rate: PKR $_hourlyRate/hr · Radius: $_radiusKm km',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Completed: $completedCount · Earnings: ${_formatPkr(totalEarnings)} · Rating: ${averageRating.toStringAsFixed(1)} ★ ($ratingsCount)',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textDark,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _aboutMe,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 6,
                      runSpacing: 6,
                      children: _skills
                          .map(
                            (s) => Chip(
                              label: Text(
                                s,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              backgroundColor: AppColors.primarySoft,
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 20),
                    SizedBox(
                      width: 190,
                      child: ElevatedButton.icon(
                        onPressed: _openEditProfileDialog,
                        icon: const Icon(Icons.edit_rounded, size: 18),
                        label: const Text('Edit Profile'),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: 190,
                      child: OutlinedButton.icon(
                        onPressed: _signOut,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.danger,
                          side: const BorderSide(color: AppColors.danger),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text(
                          'Sign Out',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Customer Booking Requests (${entries.length})',
                  style: const TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              if (entries.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: const Text(
                    'No customer requests received yet.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.textMuted),
                  ),
                )
              else
                ...entries.map((e) => _buildJobRow(context, e)),
            ],
          ),
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String title;
  final String value;
  final Color valueColor;
  final bool starPrefix;

  const _KpiCard({
    required this.title,
    required this.value,
    required this.valueColor,
    this.starPrefix = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.textMuted,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (starPrefix) ...[
                const Icon(
                  Icons.star_rounded,
                  color: AppColors.star,
                  size: 20,
                ),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  starPrefix ? value.replaceFirst('★ ', '') : value,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: valueColor,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import '../models/hunar_models.dart';
import '../services/hunar_firestore_service.dart';
import '../theme/app_theme.dart';
import 'screen1_role_selection.dart';
import 'screen4_worker_profile.dart';
import 'screen6_chat.dart';

Map<String, dynamic> _asDocMap(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) {
    return raw.map((k, v) => MapEntry(k.toString(), v));
  }
  return const <String, dynamic>{};
}

Uint8List? _decodeWorkerAvatarBytes(Map<String, dynamic> doc) {
  final raw = ((doc['profileImageBase64'] as String?) ?? '').trim();
  if (raw.isEmpty) return null;
  try {
    return base64Decode(raw);
  } catch (_) {
    return null;
  }
}

class CustomerHomeScreen extends StatefulWidget {
  const CustomerHomeScreen({super.key});

  @override
  State<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends State<CustomerHomeScreen> {
  final HunarFirestoreService _service = HunarFirestoreService();
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _mapSearchCtrl = TextEditingController();
  final MapController _mapController = MapController();

  bool _checkingRole = true;
  bool _isPaymentDialogOpen = false;
  final Set<String> _locallyPaidBookingIds = <String>{};
  String _location = 'Wah Cantt, Pakistan';
  LatLng _selectedLatLng = const LatLng(33.7660, 72.7727);
  bool _searchingMap = false;

  final Map<String, LatLng> _areaCoordsCache = {};
  final Set<String> _resolvingAreas = {};
  final Map<String, Uint8List> _workerAvatarCache = {};

  String? _selectedCategory;
  String _selectedFilter = 'Sort: Highest Rated';
  double? _maxDistanceKm;
  int? _maxHourlyRate;
  bool _showMap = true;
  bool _showAllWorkers = false;
  int _navIndex = 0;

  final List<String> _filterChips = const [
    'Sort: Highest Rated',
    'Sort: Nearest',
    'Price: Low to High',
    'Within 5 km',
    'Verified Only',
  ];

  @override
  void initState() {
    super.initState();
    _enforceCustomerOnlyAccess();
  }

  Future<void> _enforceCustomerOnlyAccess() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const RoleSelectionScreen()),
        (_) => false,
      );
      return;
    }

    try {
      final userSnap = await _db.collection('users').doc(user.uid).get();
      final userData = _asDocMap(userSnap.data());
      final role =
          ((userData['role']) ?? '').toString().trim().toLowerCase();

      if (userData['isBlocked'] == true) {
        await FirebaseAuth.instance.signOut();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('This account has been blocked.'),
            backgroundColor: AppColors.danger,
          ),
        );
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const RoleSelectionScreen()),
          (_) => false,
        );
        return;
      }

      if (role == 'worker') {
        await FirebaseAuth.instance.signOut();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Worker account cannot log in as Customer. Use Worker login.',
            ),
            backgroundColor: AppColors.danger,
          ),
        );
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const RoleSelectionScreen()),
          (_) => false,
        );
        return;
      }
    } catch (_) {}

    if (mounted) {
      setState(() => _checkingRole = false);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _mapSearchCtrl.dispose();
    super.dispose();
  }

  void _triggerForcedPaymentIfNeeded(List<BookingItem> bookings) {
    if (_checkingRole || !mounted || _isPaymentDialogOpen) return;

    BookingItem? unpaidCompleted;
    for (final b in bookings) {
      if (b.status == 'Completed' &&
          !b.isPaid &&
          !_locallyPaidBookingIds.contains(b.id)) {
        unpaidCompleted = b;
        break;
      }
    }
    if (unpaidCompleted == null) return;

    final target = unpaidCompleted;
    _isPaymentDialogOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        _isPaymentDialogOpen = false;
        return;
      }
      _openPaymentPromptDialog(target);
    });
  }

  Stream<List<BookingItem>> _watchVisibleCustomerBookings() {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? _service.currentUserId;
    return _db.collection('bookings').snapshots().map((snap) {
      final items = <BookingItem>[];
      for (final doc in snap.docs) {
        final d = _asDocMap(doc.data());
        final customerId = ((d['customerId'] as String?) ?? '').trim();
        if (uid.isNotEmpty && customerId.isNotEmpty && customerId != uid) {
          continue;
        }
        if (d['hiddenForCustomer'] == true) continue;

        final dateStr = (d['date'] as String?) ?? 'Dec 10';
        final timeStr = (d['time'] as String?) ?? '10:30 AM';
        final paidFlag =
            d['isPaid'] == true || _locallyPaidBookingIds.contains(doc.id);

        items.add(
          BookingItem(
            id: doc.id,
            workerName: (d['workerName'] as String?) ?? 'Worker',
            category: (d['category'] as String?) ??
                (d['service'] as String?) ??
                'Service',
            scheduleText: '$dateStr · $timeStr',
            amountPkr: ((d['estimatedTotalPkr'] as num?) ?? 800).toInt(),
            status: (d['status'] as String?) ?? 'Pending',
            isPaid: paidFlag,
            userRating: (d['userRating'] as num?)?.toDouble(),
          ),
        );
      }
      return items;
    });
  }

  Future<void> _deleteBooking(BookingItem booking) async {
    final isBeforeCompletion =
        booking.status != 'Completed' && !booking.isPaid;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Booking'),
        content: Text(
          isBeforeCompletion
              ? 'Delete booking with ${booking.workerName} (${booking.category}) before completion? It will also be removed from the worker\'s active list.'
              : 'Hide booking with ${booking.workerName} (${booking.category}) from your history?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              minimumSize: const Size(90, 38),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final docRef = _db.collection('bookings').doc(booking.id);
      final snap = await docRef.get();
      final data = _asDocMap(snap.data());
      final currentStatus =
          ((data['status'] as String?) ?? booking.status).trim();
      final alreadyPaid = data['isPaid'] == true || booking.isPaid;
      final removeFromWorker =
          currentStatus != 'Completed' && !alreadyPaid;

      final updateMap = <String, dynamic>{
        'hiddenForCustomer': true,
        'hiddenForCustomerAt': FieldValue.serverTimestamp(),
      };

      if (removeFromWorker) {
        updateMap['deletedBeforeCompletionByCustomer'] = true;
        updateMap['status'] = 'Cancelled';
        updateMap['cancelledAt'] = FieldValue.serverTimestamp();
      }

      await docRef.set(updateMap, SetOptions(merge: true));

      final workerId = ((data['workerId'] as String?) ?? '').trim();
      if (removeFromWorker && workerId.isNotEmpty) {
        await _db.collection('notifications').add({
          'targetUserId': workerId,
          'title': 'Booking Cancelled by Customer',
          'body':
              '${_service.currentUserName} deleted ${booking.category} booking before completion.',
          'type': 'booking_cancelled',
          'bookingId': booking.id,
          'isRead': false,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            removeFromWorker
                ? 'Booking deleted for you and removed from worker.'
                : 'Removed from your booking history.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to update history: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    }
  }

  Future<void> _clearAllBookings(List<BookingItem> bookings) async {
    if (bookings.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear All Bookings'),
        content: Text(
          'Delete all ${bookings.length} booking(s) from your history? Incomplete bookings will also be removed from the worker.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              minimumSize: const Size(100, 38),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final batch = _db.batch();
      for (final b in bookings) {
        final removeFromWorker = b.status != 'Completed' && !b.isPaid;
        final payload = <String, dynamic>{
          'hiddenForCustomer': true,
          'hiddenForCustomerAt': FieldValue.serverTimestamp(),
        };
        if (removeFromWorker) {
          payload['deletedBeforeCompletionByCustomer'] = true;
          payload['status'] = 'Cancelled';
          payload['cancelledAt'] = FieldValue.serverTimestamp();
        }
        batch.set(
          _db.collection('bookings').doc(b.id),
          payload,
          SetOptions(merge: true),
        );
      }
      await batch.commit();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Your booking history has been cleared.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to clear history: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    }
  }

  Future<void> _respondToCompletionVerification(
    BookingItem booking, {
    required bool approved,
  }) async {
    final docRef = _db.collection('bookings').doc(booking.id);
    try {
      final snap = await docRef.get();
      final data = _asDocMap(snap.data());
      final workerId = ((data['workerId'] as String?) ?? '').trim();
      final customerId =
          ((data['customerId'] as String?) ?? _service.currentUserId).trim();
      final amount =
          ((data['estimatedTotalPkr'] as num?)?.toInt()) ?? booking.amountPkr;

      if (approved) {
        await docRef.update({
          'status': 'Completed',
          'completionVerified': true,
          'verifiedAt': FieldValue.serverTimestamp(),
        });

        if (workerId.isNotEmpty) {
          await _db.collection('notifications').add({
            'targetUserId': workerId,
            'title': 'Task Marked Completed',
            'body':
                'Customer confirmed completion for ${booking.category} booking.',
            'bookingId': booking.id,
            'isRead': false,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }

        if (customerId.isNotEmpty) {
          await _db.collection('notifications').add({
            'targetUserId': customerId,
            'title': 'Payment Required — Pay Now',
            'body':
                '${booking.workerName} completed ${booking.category}. Please pay PKR $amount now.',
            'type': 'payment_due',
            'bookingId': booking.id,
            'isRead': false,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }

        if (!mounted) return;
        final updatedBooking = BookingItem(
          id: booking.id,
          workerName: booking.workerName,
          category: booking.category,
          scheduleText: booking.scheduleText,
          amountPkr: amount,
          status: 'Completed',
          isPaid: false,
          userRating: booking.userRating,
        );
        _isPaymentDialogOpen = true;
        await _openPaymentPromptDialog(updatedBooking);
      } else {
        await docRef.update({
          'status': 'Accepted',
          'completionVerified': false,
          'completionRejectedAt': FieldValue.serverTimestamp(),
        });
        if (workerId.isNotEmpty) {
          await _db.collection('notifications').add({
            'targetUserId': workerId,
            'title': 'Completion Not Confirmed',
            'body':
                'Customer selected No for ${booking.category} completion. Please finish remaining work.',
            'bookingId': booking.id,
            'isRead': false,
            'createdAt': FieldValue.serverTimestamp(),
          });
        }
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Not marked completed. Worker has been notified.',
            ),
            backgroundColor: AppColors.warning,
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update verification: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    }
  }

  Future<void> _completePaymentForBooking(BookingItem item) async {
    _locallyPaidBookingIds.add(item.id);
    if (mounted) {
      setState(() {});
    }

    try {
      await _service.markBookingPaid(
        item.id,
        item.workerName,
        item.amountPkr,
      );
      await _db.collection('bookings').doc(item.id).set({
        'isPaid': true,
        'paidAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Payment of PKR ${item.amountPkr} completed!'),
          backgroundColor: AppColors.success,
        ),
      );
      _openRatingDialog(item);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Payment recorded locally. Syncing: $e'),
          backgroundColor: AppColors.warning,
        ),
      );
      _openRatingDialog(item);
    }
  }

  Future<void> _openPaymentPromptDialog(BookingItem item) async {
    if (!mounted) {
      _isPaymentDialogOpen = false;
      return;
    }

    bool paymentTapped = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('Pay Now'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Task with ${item.workerName} (${item.category}) is completed. Please pay now.',
                style: const TextStyle(fontSize: 13.5),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primarySoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Amount to Pay: PKR ${item.amountPkr}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primary,
                  ),
                ),
              ),
            ],
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 44),
                ),
                onPressed: () {
                  if (paymentTapped) return;
                  paymentTapped = true;
                  _locallyPaidBookingIds.add(item.id);
                  _isPaymentDialogOpen = false;
                  Navigator.of(ctx).pop();
                },
                icon: const Icon(Icons.payments_outlined, size: 18),
                label: const Text('Pay Now'),
              ),
            ),
          ],
        ),
      ),
    );

    _isPaymentDialogOpen = false;

    if (paymentTapped && mounted) {
      await _completePaymentForBooking(item);
    }
  }

  void _openLiveWorkerTracker(BookingItem booking) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _LiveWorkerTrackingSheet(
        booking: booking,
        fallbackCustomerLatLng: _selectedLatLng,
      ),
    );
  }

  void _applyCoordinates(String placeName, LatLng coords) {
    setState(() {
      _location = placeName;
      _selectedLatLng = coords;
    });
    if (_showMap) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          _mapController.move(coords, 13.5);
        } catch (_) {}
      });
    }
  }

  Future<LatLng?> _geocodeQuery(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return null;

    final cacheKey = trimmed.toLowerCase();
    if (_areaCoordsCache.containsKey(cacheKey)) {
      return _areaCoordsCache[cacheKey];
    }

    try {
      final uri = Uri.https(
        'nominatim.openstreetmap.org',
        '/search',
        {
          'q': trimmed,
          'format': 'json',
          'limit': '1',
        },
      );
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'HunarHubApp/1.0'},
      );
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List<dynamic>;
        if (list.isNotEmpty) {
          final item = list.first as Map<String, dynamic>;
          final lat = double.parse(item['lat'].toString());
          final lon = double.parse(item['lon'].toString());
          final coords = LatLng(lat, lon);
          _areaCoordsCache[cacheKey] = coords;
          return coords;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _searchLocationByQuery(String rawQuery) async {
    final query = rawQuery.trim();
    if (query.isEmpty) return;

    setState(() => _searchingMap = true);
    try {
      final uri = Uri.https(
        'nominatim.openstreetmap.org',
        '/search',
        {
          'q': query,
          'format': 'json',
          'limit': '1',
        },
      );
      final res = await http.get(
        uri,
        headers: {'User-Agent': 'HunarHubApp/1.0'},
      );
      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List<dynamic>;
        if (list.isNotEmpty) {
          final item = list.first as Map<String, dynamic>;
          final lat = double.parse(item['lat'].toString());
          final lon = double.parse(item['lon'].toString());
          final displayName = (item['display_name'] as String?) ?? query;
          final shortName = displayName.split(',').take(2).join(',').trim();
          final resolved = LatLng(lat, lon);
          _areaCoordsCache[query.toLowerCase()] = resolved;
          _applyCoordinates(
            shortName.isEmpty ? query : shortName,
            resolved,
          );
          return;
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Location not found. Try another search.')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not search location right now.')),
      );
    } finally {
      if (mounted) setState(() => _searchingMap = false);
    }
  }

  Future<void> _openLocationSearchDialog() async {
    final dialogCtrl = TextEditingController(text: _location);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Search Location'),
        content: TextField(
          controller: dialogCtrl,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onSubmitted: (val) async {
            Navigator.pop(ctx);
            _mapSearchCtrl.text = val.trim();
            await _searchLocationByQuery(val);
          },
          decoration: const InputDecoration(
            hintText: 'Enter area, sector, or city...',
            prefixIcon: Icon(Icons.search_rounded),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(minimumSize: const Size(100, 40)),
            onPressed: () async {
              final q = dialogCtrl.text.trim();
              Navigator.pop(ctx);
              _mapSearchCtrl.text = q;
              await _searchLocationByQuery(q);
            },
            child: const Text('Search'),
          ),
        ],
      ),
    );
  }

  void _scheduleWorkerAreaGeocode(String area) {
    final cleanArea = area.trim();
    if (cleanArea.isEmpty) return;
    final key = cleanArea.toLowerCase();
    if (_areaCoordsCache.containsKey(key) || _resolvingAreas.contains(key)) {
      return;
    }

    _resolvingAreas.add(key);
    Future<void>(() async {
      final query =
          key.contains('pakistan') ? cleanArea : '$cleanArea, Pakistan';
      final coords =
          await _geocodeQuery(query) ?? await _geocodeQuery(cleanArea);
      _resolvingAreas.remove(key);
      if (coords != null && mounted) {
        setState(() {
          _areaCoordsCache[key] = coords;
        });
      }
    });
  }

  LatLng _offsetCoordsForWorker(LatLng base, String uid) {
    int hash = 0;
    for (final code in uid.codeUnits) {
      hash = (hash * 31 + code) & 0x7fffffff;
    }
    final angle = (hash % 360) * (math.pi / 180.0);
    const smallSpreadDeg = 0.0045;
    return LatLng(
      base.latitude + smallSpreadDeg * math.cos(angle),
      base.longitude + smallSpreadDeg * math.sin(angle),
    );
  }

  LatLng? _resolveWorkerCoords(
      String uid, Map<String, dynamic> uDoc, String area) {
    final lat = (uDoc['lat'] as num?)?.toDouble() ??
        (uDoc['latitude'] as num?)?.toDouble();
    final lng = (uDoc['lng'] as num?)?.toDouble() ??
        (uDoc['longitude'] as num?)?.toDouble();
    if (lat != null && lng != null) {
      return LatLng(lat, lng);
    }

    final cleanArea = area.trim();
    if (cleanArea.isNotEmpty) {
      final cached = _areaCoordsCache[cleanArea.toLowerCase()];
      if (cached != null) {
        return _offsetCoordsForWorker(cached, uid);
      }
      _scheduleWorkerAreaGeocode(cleanArea);
    }
    return null;
  }

  double _distanceKmBetween(LatLng a, LatLng b) {
    const earthRadiusKm = 6371.0;
    final dLat = _degToRad(b.latitude - a.latitude);
    final dLng = _degToRad(b.longitude - a.longitude);
    final lat1 = _degToRad(a.latitude);
    final lat2 = _degToRad(b.latitude);

    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
    final km = earthRadiusKm * c;
    return double.parse((km < 0.2 ? 0.2 : km).toStringAsFixed(1));
  }

  double _degToRad(double deg) => deg * (math.pi / 180.0);

  void _openWorkerProfile(WorkerItem worker) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => WorkerProfileScreen(worker: worker),
      ),
    );
  }

  String _cleanNameFromEmail(String email) {
    final local = email.split('@').first.trim();
    if (local.isEmpty) return 'Worker';
    return local
        .replaceAll(RegExp(r'[._-]+'), ' ')
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .map((p) => p[0].toUpperCase() + p.substring(1).toLowerCase())
        .join(' ');
  }

  String _extractCategory(Map<String, dynamic> doc) {
    final candidates = [
      doc['category'],
      doc['trade'],
      doc['profession'],
      doc['service'],
      doc['specialization'],
    ];
    for (final c in candidates) {
      if (c is String && c.trim().isNotEmpty) {
        return c.trim();
      }
    }
    return '';
  }

  WorkerItem _workerFromUserDoc(String uid, Map<String, dynamic> uDoc) {
    final decodedBytes = _decodeWorkerAvatarBytes(uDoc);
    if (decodedBytes != null) {
      _workerAvatarCache[uid] = decodedBytes;
    }

    final rawCategory = _extractCategory(uDoc);
    final category = rawCategory.isEmpty ? 'General' : rawCategory;

    final email = ((uDoc['email'] as String?) ?? '').trim();
    final rawName = ((uDoc['name'] as String?) ?? '').trim();
    final name = rawName.isNotEmpty
        ? rawName
        : (email.contains('@') ? _cleanNameFromEmail(email) : 'Worker');

    final area = ((uDoc['area'] as String?) ??
            (uDoc['location'] as String?) ??
            (uDoc['city'] as String?) ??
            '')
        .trim();
    final resolvedArea = area.isEmpty ? 'Area Not Set' : area;

    final workerCoords = _resolveWorkerCoords(uid, uDoc, resolvedArea);
    final computedDist = workerCoords != null
        ? _distanceKmBetween(_selectedLatLng, workerCoords)
        : 99.0;

    final aboutRaw =
        ((uDoc['about'] as String?) ?? (uDoc['bio'] as String?) ?? '').trim();
    final about = aboutRaw.isNotEmpty
        ? aboutRaw
        : 'Registered $category serving $resolvedArea.';

    final rawSkills = uDoc['skills'];
    final List<String> skills = rawSkills is List
        ? rawSkills
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : <String>[category];

    final rawPortfolio = uDoc['portfolioTitles'];
    final List<String> portfolioTitles = rawPortfolio is List
        ? rawPortfolio
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : <String>['$category Service', 'Home Inspection', 'Quick Repair'];

    final onlineFlag = (uDoc['isOnline'] as bool?) ?? true;
    final availableFlag = (uDoc['isAvailable'] as bool?) ?? onlineFlag;

    return WorkerItem(
      id: uid,
      name: name,
      category: category,
      area: resolvedArea,
      distanceKm: computedDist,
      hourlyRate: ((uDoc['hourlyRate'] as num?) ?? 800).toInt(),
      rating: ((uDoc['rating'] as num?) ?? 0.0).toDouble(),
      reviewsCount: ((uDoc['reviewsCount'] as num?) ?? 0).toInt(),
      experienceYears: ((uDoc['experienceYears'] as num?) ?? 2).toInt(),
      isVerified: (uDoc['isVerified'] as bool?) ?? true,
      isAvailable: availableFlag && onlineFlag,
      about: about,
      skills: skills.isEmpty ? <String>[category] : skills,
      portfolioTitles: portfolioTitles.isEmpty
          ? <String>['$category Service', 'Home Inspection', 'Quick Repair']
          : portfolioTitles,
    );
  }

  Stream<List<WorkerItem>> _watchRegisteredWorkers() {
    return _db.collection('users').snapshots().asyncMap((snap) async {
      final Map<String, Map<String, dynamic>> workerProfilesById = {};
      final Map<String, Map<String, dynamic>> workerProfilesByEmail = {};

      try {
        final workersSnap = await _db.collection('workers').get();
        for (final wDoc in workersSnap.docs) {
          final wData = _asDocMap(wDoc.data());
          workerProfilesById[wDoc.id] = wData;
          final wEmail =
              ((wData['email'] as String?) ?? '').trim().toLowerCase();
          if (wEmail.isNotEmpty) {
            workerProfilesByEmail[wEmail] = wData;
          }
        }
      } catch (_) {}

      final List<WorkerItem> workers = [];
      for (final doc in snap.docs) {
        final userData = _asDocMap(doc.data());
        final role = ((userData['role'] as String?) ?? '').trim().toLowerCase();
        if (role == 'customer') continue;
        final hasWorkerProfile = workerProfilesById.containsKey(doc.id);
        if (role != 'worker' && !hasWorkerProfile) continue;
        if (userData['isBlocked'] == true) continue;

        final uEmail =
            ((userData['email'] as String?) ?? '').trim().toLowerCase();
        final extraProfile = workerProfilesById[doc.id] ??
            (uEmail.isNotEmpty ? workerProfilesByEmail[uEmail] : null);

        final merged = <String, dynamic>{
          ...?extraProfile,
          ...userData,
        };

        final wCat = extraProfile != null ? _extractCategory(extraProfile) : '';
        if (wCat.isNotEmpty) {
          merged['category'] = wCat;
        }

        final wPic =
            extraProfile != null ? _decodeWorkerAvatarBytes(extraProfile) : null;
        if (wPic != null) {
          merged['profileImageBase64'] = extraProfile!['profileImageBase64'];
        }

        workers.add(_workerFromUserDoc(doc.id, merged));
      }
      return workers;
    });
  }

  String _singularizeQuery(String token) {
    if (token.endsWith('ies') && token.length > 3) {
      return '${token.substring(0, token.length - 3)}y';
    }
    if (token.endsWith('s') && token.length > 2) {
      return token.substring(0, token.length - 1);
    }
    return token;
  }

  bool _matchesSearchQuery(WorkerItem w, String rawQuery) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    final qSingular = _singularizeQuery(q);

    final haystack = [
      w.name,
      w.category,
      w.area,
      w.about,
      ...w.skills,
    ].join(' ').toLowerCase();

    return haystack.contains(q) ||
        (qSingular.isNotEmpty && haystack.contains(qSingular));
  }

  List<WorkerItem> _applyFilters(List<WorkerItem> source) {
    var list = source.where((w) {
      final matchesSearch = _matchesSearchQuery(w, _searchCtrl.text);

      final matchesCategory = _selectedCategory == null ||
          w.category.toLowerCase() == _selectedCategory!.toLowerCase();

      final matchesVerified =
          _selectedFilter != 'Verified Only' || w.isVerified;

      final effectiveMaxKm =
          _selectedFilter == 'Within 5 km' ? 5.0 : _maxDistanceKm;
      final matchesDistance =
          effectiveMaxKm == null || w.distanceKm <= effectiveMaxKm;

      final matchesPrice =
          _maxHourlyRate == null || w.hourlyRate <= _maxHourlyRate!;

      return matchesSearch &&
          matchesCategory &&
          matchesVerified &&
          matchesDistance &&
          matchesPrice;
    }).toList();

    if (_selectedFilter == 'Sort: Nearest') {
      list.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
    } else if (_selectedFilter == 'Price: Low to High') {
      list.sort((a, b) => a.hourlyRate.compareTo(b.hourlyRate));
    } else {
      list.sort((a, b) => b.rating.compareTo(a.rating));
    }

    return list;
  }

  Future<void> _openFilterSheet() async {
    double distSlider = _maxDistanceKm ?? 15.0;
    double rateSlider = (_maxHourlyRate ?? 2500).toDouble();

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Filter Workers',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              Text('Max Distance: ${distSlider.toStringAsFixed(1)} km'),
              Slider(
                min: 1,
                max: 50,
                divisions: 49,
                value: distSlider.clamp(1, 50),
                activeColor: AppColors.primary,
                onChanged: (v) => setSheetState(() => distSlider = v),
              ),
              Text('Max Hourly Rate: PKR ${rateSlider.toInt()}/hr'),
              Slider(
                min: 400,
                max: 3000,
                divisions: 26,
                value: rateSlider,
                activeColor: AppColors.primary,
                onChanged: (v) => setSheetState(() => rateSlider = v),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        setState(() {
                          _maxDistanceKm = null;
                          _maxHourlyRate = null;
                          _selectedCategory = null;
                        });
                        Navigator.pop(ctx);
                      },
                      child: const Text('Reset'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () {
                        setState(() {
                          _maxDistanceKm = distSlider;
                          _maxHourlyRate = rateSlider.toInt();
                        });
                        Navigator.pop(ctx);
                      },
                      child: const Text('Apply Filters'),
                    ),
                  ),
                ],
              ),
            ],
          ),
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
      builder: (ctx) {
        return SafeArea(
          child: StreamBuilder<QuerySnapshot<dynamic>>(
            stream: _db
                .collection('notifications')
                .where('targetUserId', isEqualTo: _service.currentUserId)
                .snapshots(),
            builder: (context, snap) {
              final docs = snap.data?.docs ?? const [];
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
                          'Notifications',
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
                        padding: EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: Text(
                            'No notifications yet.',
                            textAlign: TextAlign.center,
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
                            final data = _asDocMap(docs[i].data());
                            final unread = data['isRead'] != true;
                            return ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: CircleAvatar(
                                backgroundColor: unread
                                    ? AppColors.primarySoft
                                    : AppColors.primaryTint,
                                child: Icon(
                                  Icons.notifications_active_outlined,
                                  color: unread
                                      ? AppColors.primary
                                      : AppColors.textMuted,
                                  size: 20,
                                ),
                              ),
                              title: Text(
                                (data['title'] as String?) ?? 'Update',
                                style: TextStyle(
                                  fontWeight: unread
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              subtitle: Text(
                                (data['body'] as String?) ?? '',
                                style: const TextStyle(fontSize: 12.5),
                              ),
                              trailing: IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: AppColors.danger,
                                  size: 20,
                                ),
                                onPressed: () => docs[i].reference.delete(),
                              ),
                              onTap: () =>
                                  docs[i].reference.update({'isRead': true}),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  Future<void> _syncWorkerRatingInFirestore({
    required String bookingId,
    required int stars,
  }) async {
    try {
      final bookingSnap = await _db.collection('bookings').doc(bookingId).get();
      final bData = _asDocMap(bookingSnap.data());
      final workerId = ((bData['workerId'] as String?) ?? '').trim();
      if (workerId.isEmpty) return;

      final ratedBookingsSnap = await _db
          .collection('bookings')
          .where('workerId', isEqualTo: workerId)
          .get();

      double sum = 0;
      int count = 0;
      for (final d in ratedBookingsSnap.docs) {
        final m = _asDocMap(d.data());
        final r = (m['userRating'] as num?)?.toDouble();
        if (r != null && r > 0) {
          sum += r;
          count++;
        }
      }

      final avgRating =
          count > 0 ? double.parse((sum / count).toStringAsFixed(1)) : 0.0;

      await _db.collection('workers').doc(workerId).set({
        'rating': avgRating,
        'reviewsCount': count,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      await _db.collection('users').doc(workerId).set({
        'rating': avgRating,
        'reviewsCount': count,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  void _openRatingDialog(BookingItem item) {
    int stars = item.userRating?.toInt() ?? 5;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Rate ${item.workerName}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'How was the worker\'s service?',
                style: TextStyle(fontSize: 13, color: AppColors.textMuted),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(5, (i) {
                  return IconButton(
                    onPressed: () => setDialogState(() => stars = i + 1),
                    icon: Icon(
                      i < stars ? Icons.star_rounded : Icons.star_border_rounded,
                      color: AppColors.star,
                      size: 34,
                    ),
                  );
                }),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(minimumSize: const Size(110, 42)),
              onPressed: () async {
                Navigator.pop(ctx);
                await _service.submitBookingRating(
                  bookingId: item.id,
                  workerName: item.workerName,
                  stars: stars,
                );
                await _syncWorkerRatingInFirestore(
                  bookingId: item.id,
                  stars: stars,
                );
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Rated ${item.workerName} $stars ★')),
                );
              },
              child: const Text('Submit'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _signOut() async {
    await FirebaseAuth.instance.signOut();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const RoleSelectionScreen()),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingRole) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      body: SafeArea(
        child: StreamBuilder<List<WorkerItem>>(
          stream: _watchRegisteredWorkers(),
          builder: (context, workersSnap) {
            final allWorkers = workersSnap.data ?? const <WorkerItem>[];
            final filteredWorkers = _applyFilters(allWorkers);

            return StreamBuilder<List<BookingItem>>(
              stream: _watchVisibleCustomerBookings(),
              builder: (context, bookingsSnap) {
                final bookings = bookingsSnap.data ?? const <BookingItem>[];
                _triggerForcedPaymentIfNeeded(bookings);

                return SingleChildScrollView(
                  child: ResponsiveContainer(
                    maxWidth: 1020,
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                    child: _buildCurrentNavTab(
                      context,
                      allWorkers: allWorkers,
                      filteredWorkers: filteredWorkers,
                      bookings: bookings,
                      loadingWorkers:
                          workersSnap.connectionState == ConnectionState.waiting &&
                              allWorkers.isEmpty,
                    ),
                  ),
                );
              },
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
            icon: Icon(Icons.home_rounded),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.calendar_today_outlined),
            label: 'Bookings',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.chat_bubble_outline),
            label: 'Messages',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            label: 'Profile',
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentNavTab(
    BuildContext context, {
    required List<WorkerItem> allWorkers,
    required List<WorkerItem> filteredWorkers,
    required List<BookingItem> bookings,
    required bool loadingWorkers,
  }) {
    if (_navIndex == 1) {
      return _buildBookingsTab(bookings);
    }
    if (_navIndex == 2) {
      return _buildMessagesTab(context, bookings, allWorkers);
    }
    if (_navIndex == 3) {
      return _buildProfileTab(bookings.length);
    }
    return _buildHomeTab(
      context,
      allWorkers: allWorkers,
      filteredWorkers: filteredWorkers,
      bookings: bookings,
      loadingWorkers: loadingWorkers,
    );
  }

  Widget _buildHomeTab(
    BuildContext context, {
    required List<WorkerItem> allWorkers,
    required List<WorkerItem> filteredWorkers,
    required List<BookingItem> bookings,
    required bool loadingWorkers,
  }) {
    final width = MediaQuery.of(context).size.width;
    final catCols = width >= 900 ? 6 : 3;
    final visibleWorkers =
        _showAllWorkers ? filteredWorkers : filteredWorkers.take(3).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.primarySoft,
              child: Icon(Icons.person, color: AppColors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.location_on_outlined,
                        size: 14,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          _location,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: _openLocationSearchDialog,
                        child: const Text(
                          'Change',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.primary,
                            fontWeight: FontWeight.w600,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    'Salam, ${_service.currentUserName}!',
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textDark,
                    ),
                  ),
                ],
              ),
            ),
            StreamBuilder<QuerySnapshot<dynamic>>(
              stream: _db
                  .collection('notifications')
                  .where('targetUserId', isEqualTo: _service.currentUserId)
                  .snapshots(),
              builder: (context, snap) {
                final docs = snap.data?.docs ?? const [];
                final unreadCount = docs
                    .where((d) => _asDocMap(d.data())['isRead'] != true)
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
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _searchCtrl,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Search plumber, electrician, name, or area...',
            prefixIcon:
                const Icon(Icons.search_rounded, color: AppColors.primary),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_searchCtrl.text.trim().isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () => setState(() => _searchCtrl.clear()),
                  ),
                IconButton(
                  icon: const Icon(Icons.tune_rounded, size: 20),
                  onPressed: _openFilterSheet,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: _filterChips.map((chip) {
              final selected = _selectedFilter == chip;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(chip),
                  selected: selected,
                  selectedColor: AppColors.primary,
                  backgroundColor: AppColors.primarySoft,
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selected ? Colors.white : AppColors.textDark,
                  ),
                  side: BorderSide.none,
                  onSelected: (_) => setState(() => _selectedFilter = chip),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Service Categories',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
            ),
            if (_selectedCategory != null)
              GestureDetector(
                onTap: () => setState(() => _selectedCategory = null),
                child: const Text(
                  'Show All',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AppColors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              const Text(
                'Ranked by Rating',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
          ],
        ),
        const SizedBox(height: 12),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: kServiceCategories.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: catCols,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: width >= 900 ? 1.35 : 1.55,
          ),
          itemBuilder: (context, index) {
            final cat = kServiceCategories[index];
            final isSelected = _selectedCategory == cat.name;
            return InkWell(
              onTap: () => setState(
                () => _selectedCategory = isSelected ? null : cat.name,
              ),
              borderRadius: BorderRadius.circular(14),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                decoration: BoxDecoration(
                  color: isSelected ? AppColors.primary : AppColors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isSelected ? AppColors.primary : AppColors.border,
                  ),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      cat.icon,
                      size: 22,
                      color: isSelected ? Colors.white : AppColors.primary,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      cat.name,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: isSelected ? Colors.white : AppColors.textDark,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Nearby Map',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
            ),
            TextButton.icon(
              onPressed: () => setState(() => _showMap = !_showMap),
              style: TextButton.styleFrom(
                backgroundColor: AppColors.primarySoft,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              ),
              icon: const Icon(Icons.map_outlined, size: 16),
              label: Text(
                _showMap ? 'Hide Map' : 'Show Map',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
        if (_showMap) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _mapSearchCtrl,
            textInputAction: TextInputAction.search,
            onSubmitted: _searchLocationByQuery,
            decoration: InputDecoration(
              hintText: 'Search location...',
              prefixIcon: const Icon(
                Icons.location_on_outlined,
                color: AppColors.primary,
              ),
              suffixIcon: _searchingMap
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : IconButton(
                      icon: const Icon(Icons.search),
                      onPressed: () =>
                          _searchLocationByQuery(_mapSearchCtrl.text),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Container(
            height: 220,
            width: double.infinity,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.border),
            ),
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: _selectedLatLng,
                    initialZoom: 13.5,
                    minZoom: 4,
                    maxZoom: 18,
                    interactionOptions: const InteractionOptions(
                      flags: InteractiveFlag.all,
                    ),
                  ),
                  children: [
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.hunarhub.app',
                    ),
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: _selectedLatLng,
                          width: 46,
                          height: 46,
                          child: const Icon(
                            Icons.location_on,
                            color: Colors.red,
                            size: 40,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                Positioned(
                  left: 10,
                  bottom: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$_location (${_selectedLatLng.latitude.toStringAsFixed(4)}, ${_selectedLatLng.longitude.toStringAsFixed(4)})',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Nearby Workers',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
            ),
            GestureDetector(
              onTap: () => setState(() => _showAllWorkers = !_showAllWorkers),
              child: Text(
                _showAllWorkers
                    ? 'Show Less'
                    : 'View All (${filteredWorkers.length})',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppColors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (loadingWorkers)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (visibleWorkers.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: const Text(
              'No worker accounts found in database.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted),
            ),
          )
        else
          ...visibleWorkers.map(
            (worker) => _WorkerListCard(
              worker: worker,
              avatarBytes: _workerAvatarCache[worker.id],
              onViewProfile: () => _openWorkerProfile(worker),
            ),
          ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'My Bookings & History',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
            ),
            Row(
              children: [
                if (bookings.isNotEmpty)
                  GestureDetector(
                    onTap: () => _clearAllBookings(bookings),
                    child: const Padding(
                      padding: EdgeInsets.only(right: 12),
                      child: Text(
                        'Delete All',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.danger,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                GestureDetector(
                  onTap: () => setState(() => _navIndex = 1),
                  child: Text(
                    '${bookings.length} Total',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildBookingsCard(bookings),
      ],
    );
  }

  Widget _buildBookingsTab(List<BookingItem> bookings) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'My Bookings & History',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
            ),
            if (bookings.isNotEmpty)
              TextButton.icon(
                onPressed: () => _clearAllBookings(bookings),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('Delete All'),
              ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Live status updates, chat, cash payment confirmation, and ratings.',
          style: TextStyle(fontSize: 13, color: AppColors.textMuted),
        ),
        const SizedBox(height: 16),
        _buildBookingsCard(bookings),
      ],
    );
  }

  Widget _buildBookingsCard(List<BookingItem> bookings) {
    if (bookings.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.border),
        ),
        child: const Text(
          'No bookings yet. Tap "View Profile" on a worker to send a booking request.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.textMuted),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: bookings.map((b) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: const BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${b.workerName} · ${b.category}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        b.status == 'CompletionPending'
                            ? 'Have worker completed the task?'
                            : (b.isPaid
                                ? 'Paid · PKR ${b.amountPkr} Cash'
                                : b.scheduleText),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: b.status == 'CompletionPending'
                              ? FontWeight.w700
                              : FontWeight.normal,
                          color: b.status == 'CompletionPending'
                              ? AppColors.primary
                              : AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildBookingActions(b),
                IconButton(
                  tooltip: 'Delete Booking',
                  onPressed: () => _deleteBooking(b),
                  icon: const Icon(
                    Icons.delete_outline,
                    color: AppColors.danger,
                    size: 20,
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildMessagesTab(
    BuildContext context,
    List<BookingItem> bookings,
    List<WorkerItem> workers,
  ) {
    final threads = bookings.isNotEmpty
        ? bookings
        : workers
            .map(
              (w) => BookingItem(
                id: 'worker_chat_${w.id}',
                workerName: w.name,
                category: w.category,
                scheduleText: 'PKR ${w.hourlyRate}/hr',
                amountPkr: w.hourlyRate,
                status: 'Accepted',
              ),
            )
            .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Messages',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 4),
        const Text(
          'Open any active thread to chat in real time.',
          style: TextStyle(fontSize: 13, color: AppColors.textMuted),
        ),
        const SizedBox(height: 16),
        ...threads.map(
          (t) => Container(
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.border),
            ),
            child: ListTile(
              leading: const CircleAvatar(
                backgroundColor: AppColors.primarySoft,
                child: Icon(Icons.chat_bubble_outline, color: AppColors.primary),
              ),
              title: Text(
                t.workerName,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text('${t.category} · ${t.status}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ChatScreen(
                      bookingId: t.id,
                      peerName: t.workerName,
                      peerRole: '${t.category} · Online',
                      hourlyRate: t.amountPkr > 0 ? t.amountPkr : 800,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProfileTab(int bookingCount) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Text(
                'Customer Profile',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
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
                    const CircleAvatar(
                      radius: 44,
                      backgroundColor: AppColors.primarySoft,
                      child: Icon(
                        Icons.person_rounded,
                        size: 46,
                        color: AppColors.primary,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      _service.currentUserName,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textDark,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _service.currentUserEmail,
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
                      'Location: $_location',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: AppColors.textDark,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Coords: ${_selectedLatLng.latitude.toStringAsFixed(4)}, ${_selectedLatLng.longitude.toStringAsFixed(4)}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Total Bookings: $bookingCount',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: AppColors.textDark,
                      ),
                    ),
                    const SizedBox(height: 22),
                    SizedBox(
                      width: 180,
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBookingActions(BookingItem b) {
    if (b.status == 'Accepted') {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => _openLiveWorkerTracker(b),
            child: const _StatusPill(
              text: 'Track Live',
              bg: AppColors.successSoft,
              fg: AppColors.success,
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => ChatScreen(
                    bookingId: b.id,
                    peerName: b.workerName,
                    peerRole: '${b.category} · Online',
                    hourlyRate: b.amountPkr > 0 ? b.amountPkr : 800,
                  ),
                ),
              );
            },
            child: const _StatusPill(
              text: 'Chat',
              bg: AppColors.primary,
              fg: Colors.white,
            ),
          ),
        ],
      );
    }

    if (b.status == 'CompletionPending') {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => _respondToCompletionVerification(b, approved: true),
            child: const _StatusPill(
              text: 'Yes',
              bg: AppColors.success,
              fg: Colors.white,
            ),
          ),
          const SizedBox(width: 5),
          InkWell(
            onTap: () => _respondToCompletionVerification(b, approved: false),
            child: const _StatusPill(
              text: 'No',
              bg: AppColors.danger,
              fg: Colors.white,
            ),
          ),
        ],
      );
    }

    if (b.status == 'Completed') {
      if (!b.isPaid) {
        return const _StatusPill(
          text: 'Completed',
          bg: AppColors.successSoft,
          fg: AppColors.success,
        );
      }

      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _StatusPill(
            text: 'Paid',
            bg: AppColors.success,
            fg: Colors.white,
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => _openRatingDialog(b),
            child: _StatusPill(
              text: b.userRating != null
                  ? 'Rated ${b.userRating!.toInt()} ★'
                  : 'Rate ★',
              bg: AppColors.primarySoft,
              fg: AppColors.primary,
            ),
          ),
        ],
      );
    }

    if (b.status == 'Pending') {
      return const _StatusPill(
        text: 'Pending',
        bg: AppColors.warningSoft,
        fg: AppColors.warning,
      );
    }

    return const _StatusPill(
      text: 'Rejected',
      bg: AppColors.dangerSoft,
      fg: AppColors.danger,
    );
  }
}

class _LiveWorkerTrackingSheet extends StatelessWidget {
  final BookingItem booking;
  final LatLng fallbackCustomerLatLng;

  const _LiveWorkerTrackingSheet({
    required this.booking,
    required this.fallbackCustomerLatLng,
  });

  double _distanceKm(LatLng a, LatLng b) {
    const earthRadiusKm = 6371.0;
    final dLat = (b.latitude - a.latitude) * (math.pi / 180.0);
    final dLng = (b.longitude - a.longitude) * (math.pi / 180.0);
    final lat1 = a.latitude * (math.pi / 180.0);
    final lat2 = b.latitude * (math.pi / 180.0);

    final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
    return earthRadiusKm * c;
  }

  int _etaMinutes(double km) {
    if (km <= 0.15) return 0;
    final mins = (km / 25.0 * 60.0).ceil();
    return mins < 1 ? 1 : mins;
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: StreamBuilder<DocumentSnapshot<dynamic>>(
        stream: FirebaseFirestore.instance
            .collection('bookings')
            .doc(booking.id)
            .snapshots(),
        builder: (context, snap) {
          final data = _asDocMap(snap.data?.data());
          final custLat = (data['customerLat'] as num?)?.toDouble() ??
              fallbackCustomerLatLng.latitude;
          final custLng = (data['customerLng'] as num?)?.toDouble() ??
              fallbackCustomerLatLng.longitude;
          final custPoint = LatLng(custLat, custLng);

          final workerLat = (data['workerLat'] as num?)?.toDouble() ??
              (custLat + 0.011);
          final workerLng = (data['workerLng'] as num?)?.toDouble() ??
              (custLng + 0.009);
          final workerPoint = LatLng(workerLat, workerLng);

          final liveArea = ((data['workerLiveArea'] as String?) ??
                  (data['area'] as String?) ??
                  'Heading to your location')
              .trim();

          final km = _distanceKm(workerPoint, custPoint);
          final eta = _etaMinutes(km);
          final arrived = km <= 0.15 || data['workerArrived'] == true;

          return Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Live Tracking · ${booking.workerName}',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: arrived
                        ? AppColors.successSoft
                        : AppColors.primarySoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        arrived
                            ? Icons.check_circle_outline
                            : Icons.schedule_rounded,
                        size: 18,
                        color:
                            arrived ? AppColors.success : AppColors.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          arrived
                              ? '${booking.workerName} has arrived at your location!'
                              : 'Estimated Arrival: ~$eta min (${km.toStringAsFixed(1)} km away)',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: arrived
                                ? AppColors.success
                                : AppColors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Worker Location: $liveArea (${workerPoint.latitude.toStringAsFixed(4)}, ${workerPoint.longitude.toStringAsFixed(4)})',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  height: 230,
                  width: double.infinity,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: FlutterMap(
                    options: MapOptions(
                      initialCenter: LatLng(
                        (custPoint.latitude + workerPoint.latitude) / 2,
                        (custPoint.longitude + workerPoint.longitude) / 2,
                      ),
                      initialZoom: 13.8,
                      minZoom: 4,
                      maxZoom: 18,
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.all,
                      ),
                    ),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.hunarhub.app',
                      ),
                      PolylineLayer(
                        polylines: [
                          Polyline(
                            points: [workerPoint, custPoint],
                            color: AppColors.primary,
                            strokeWidth: 4,
                          ),
                        ],
                      ),
                      MarkerLayer(
                        markers: [
                          Marker(
                            point: custPoint,
                            width: 40,
                            height: 40,
                            child: const Icon(
                              Icons.location_on,
                              color: Colors.red,
                              size: 32,
                            ),
                          ),
                          Marker(
                            point: workerPoint,
                            width: 44,
                            height: 44,
                            child: Container(
                              decoration: BoxDecoration(
                                color: AppColors.primary,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: Colors.white, width: 2),
                              ),
                              child: const Icon(
                                Icons.engineering,
                                color: Colors.white,
                                size: 22,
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
          );
        },
      ),
    );
  }
}

class _WorkerListCard extends StatelessWidget {
  final WorkerItem worker;
  final Uint8List? avatarBytes;
  final VoidCallback onViewProfile;

  const _WorkerListCard({
    required this.worker,
    this.avatarBytes,
    required this.onViewProfile,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(12),
            ),
            child: avatarBytes != null
                ? Image.memory(
                    avatarBytes!,
                    fit: BoxFit.cover,
                    width: 54,
                    height: 54,
                  )
                : const Icon(Icons.person, color: AppColors.primary, size: 30),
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
                        worker.name,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (worker.isVerified) ...[
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.verified_rounded,
                        color: AppColors.success,
                        size: 16,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${worker.category} · ${worker.area} · ${worker.distanceKm} km · ${worker.isAvailable ? 'Available Now' : 'Busy'}',
                  style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    const Icon(Icons.star_rounded,
                        color: AppColors.star, size: 16),
                    const SizedBox(width: 3),
                    Text(
                      '${worker.rating} (${worker.reviewsCount})',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                'PKR ${worker.hourlyRate}/hr',
                style: const TextStyle(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 34,
                child: ElevatedButton(
                  onPressed: onViewProfile,
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(98, 34),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text('View Profile'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String text;
  final Color bg;
  final Color fg;

  const _StatusPill({
    required this.text,
    required this.bg,
    required this.fg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: fg,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import '../models/hunar_models.dart';
import '../theme/app_theme.dart';
import 'screen3_customer_home.dart';

class BookServiceScreen extends StatefulWidget {
  final WorkerItem worker;
  const BookServiceScreen({super.key, required this.worker});

  @override
  State<BookServiceScreen> createState() => _BookServiceScreenState();
}

class _BookServiceScreenState extends State<BookServiceScreen> {
  final _formKey = GlobalKey<FormState>();
  final _descCtrl = TextEditingController(
    text: 'Kitchen GFCI outlet keeps tripping when running appliances together.',
  );
  final _otherServiceCtrl = TextEditingController();
  final _mapSearchCtrl = TextEditingController();
  final MapController _mapController = MapController();

  String _selectedAddress = 'House 14, The Mall, Wah Cantt, Pakistan';
  LatLng _selectedLatLng = const LatLng(33.7660, 72.7727);
  bool _searchingMap = false;

  late String _selectedService;
  DateTime _selectedDate = DateTime(2026, 12, 10);
  TimeOfDay _selectedTime = const TimeOfDay(hour: 10, minute: 30);
  int _estimatedHours = 2;
  String? _photoName;
  bool _submitting = false;

  List<String> get _serviceOptions {
    final base = [
      'Circuit Breaker & Outlet Repair',
      ...widget.worker.skills,
      'Other',
    ];
    return base.toSet().toList();
  }

  String get _resolvedService {
    if (_selectedService == 'Other') {
      return _otherServiceCtrl.text.trim();
    }
    return _selectedService;
  }

  @override
  void initState() {
    super.initState();
    _selectedService = _serviceOptions.first;
  }

  @override
  void dispose() {
    _descCtrl.dispose();
    _otherServiceCtrl.dispose();
    _mapSearchCtrl.dispose();
    super.dispose();
  }

  void _applyCoordinates(String placeName, LatLng coords) {
    setState(() {
      _selectedLatLng = coords;
      if (placeName.trim().isNotEmpty) {
        _selectedAddress = placeName.trim();
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        _mapController.move(coords, 14.0);
      } catch (_) {}
    });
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
          final shortName = displayName.split(',').take(3).join(',').trim();
          _applyCoordinates(
            shortName.isEmpty ? query : shortName,
            LatLng(lat, lon),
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

  String get _formattedDate {
    final m = _selectedDate.month.toString().padLeft(2, '0');
    final d = _selectedDate.day.toString().padLeft(2, '0');
    return '$m/$d/${_selectedDate.year}';
  }

  String get _formattedTime {
    final hour12 =
        _selectedTime.hourOfPeriod == 0 ? 12 : _selectedTime.hourOfPeriod;
    final min = _selectedTime.minute.toString().padLeft(2, '0');
    final period = _selectedTime.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour12:$min $period';
  }

  int get _estimatedTotal => _estimatedHours * widget.worker.hourlyRate;

  String _formatPkr(int amount) {
    final raw = amount.toString();
    final buf = StringBuffer();
    for (int i = 0; i < raw.length; i++) {
      if (i > 0 && (raw.length - i) % 3 == 0) buf.write(',');
      buf.write(raw[i]);
    }
    return 'PKR ${buf.toString()}';
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2025, 1, 1),
      lastDate: DateTime(2028, 12, 31),
    );
    if (picked != null) {
      setState(() => _selectedDate = picked);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime,
    );
    if (picked != null) {
      setState(() => _selectedTime = picked);
    }
  }

  Future<String> _resolveCustomerName(User? user) async {
    if (user != null && user.uid.isNotEmpty) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .get();
        final dbName = ((doc.data()?['name']) ?? '').toString().trim();
        if (dbName.isNotEmpty) return dbName;
      } catch (_) {}
    }

    final display = (user?.displayName ?? '').trim();
    if (display.isNotEmpty) return display;

    final email = (user?.email ?? '').trim();
    if (email.contains('@')) {
      final local = email.split('@').first.trim();
      if (local.isNotEmpty) return local;
    }
    return 'Customer';
  }

  Future<void> _sendRequest() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.uid.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please log in as a Customer first.'),
            backgroundColor: AppColors.danger,
          ),
        );
        return;
      }

      // Check karein ke logged-in user waqai 'customer' hai, 'worker' nahi
      final userSnap = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();
      final userData = userSnap.data() ?? const <String, dynamic>{};
      final role =
          ((userData['role'] as String?) ?? '').trim().toLowerCase();

      if (role != 'customer') {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Only a Customer account can send booking requests. Please sign out and log in as Customer.',
            ),
            backgroundColor: AppColors.danger,
          ),
        );
        return;
      }

      // Self-booking ko block karein
      if (user.uid == widget.worker.id) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('You cannot send a booking request to yourself.'),
            backgroundColor: AppColors.danger,
          ),
        );
        return;
      }

      final customerId = user.uid;
      final customerName = await _resolveCustomerName(user);
      final serviceTitle = _resolvedService;

      final bookingRef =
          await FirebaseFirestore.instance.collection('bookings').add({
        'customerId': customerId,
        'customerName': customerName,
        'customerEmail': user.email ?? '',
        'workerId': widget.worker.id,
        'workerName': widget.worker.name,
        'category': widget.worker.category,
        'service': serviceTitle,
        'date': _formattedDate,
        'time': _formattedTime,
        'estimatedHours': _estimatedHours,
        'estimatedTotalPkr': _estimatedTotal,
        'description': _descCtrl.text.trim(),
        'address': _selectedAddress,
        'latitude': _selectedLatLng.latitude,
        'longitude': _selectedLatLng.longitude,
        'customerLat': _selectedLatLng.latitude,
        'customerLng': _selectedLatLng.longitude,
        'photoAttached': _photoName != null,
        'status': 'Pending',
        'isPaid': false,
        'createdAt': FieldValue.serverTimestamp(),
      });

      await FirebaseFirestore.instance.collection('notifications').add({
        'targetUserId': widget.worker.id,
        'workerName': widget.worker.name,
        'bookingId': bookingRef.id,
        'title': 'New Booking Request',
        'body':
            '$customerName requested $serviceTitle on $_formattedDate at $_formattedTime.',
        'type': 'booking',
        'isRead': false,
        'createdAt': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Booking request sent to ${widget.worker.name}!'),
        ),
      );

      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const CustomerHomeScreen()),
        (_) => false,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not send booking: $e'),
          backgroundColor: AppColors.danger,
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.worker;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => Navigator.pop(context),
          style: IconButton.styleFrom(
            side: const BorderSide(color: AppColors.border),
          ),
          icon: const Icon(Icons.arrow_back, size: 20),
        ),
        title: const Text('Book a Service'),
      ),
      body: SingleChildScrollView(
        child: ResponsiveContainer(
          maxWidth: 720,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: BoxDecoration(
                          color: AppColors.primarySoft,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.person,
                          color: AppColors.primary,
                          size: 28,
                        ),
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
                                    w.name,
                                    style: const TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (w.isVerified) ...[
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
                              '${w.category} · ${w.rating} (${w.reviewsCount} reviews)',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        'PKR ${w.hourlyRate}/hr',
                        style: const TextStyle(
                          color: AppColors.primary,
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Select Service',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  initialValue: _selectedService,
                  items: _serviceOptions
                      .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => _selectedService = val);
                  },
                ),
                if (_selectedService == 'Other') ...[
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _otherServiceCtrl,
                    decoration: const InputDecoration(
                      hintText: 'Enter custom service name...',
                    ),
                    validator: (v) {
                      if (_selectedService == 'Other' &&
                          (v == null || v.trim().isEmpty)) {
                        return 'Please enter the service name';
                      }
                      return null;
                    },
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Select Date',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          InkWell(
                            onTap: _pickDate,
                            borderRadius: BorderRadius.circular(12),
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                suffixIcon: Icon(
                                  Icons.calendar_today_outlined,
                                  size: 18,
                                ),
                              ),
                              child: Text(_formattedDate),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Select Time',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          InkWell(
                            onTap: _pickTime,
                            borderRadius: BorderRadius.circular(12),
                            child: InputDecorator(
                              decoration: const InputDecoration(
                                suffixIcon: Icon(Icons.access_time, size: 18),
                              ),
                              child: Text(_formattedTime),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Estimated Duration',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Row(
                      children: [1, 2, 3, 4].map((hrs) {
                        final active = _estimatedHours == hrs;
                        return Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: ChoiceChip(
                            label: Text('${hrs}h'),
                            selected: active,
                            selectedColor: AppColors.primary,
                            backgroundColor: AppColors.primarySoft,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: active ? Colors.white : AppColors.textDark,
                            ),
                            side: BorderSide.none,
                            onSelected: (_) =>
                                setState(() => _estimatedHours = hrs),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                const Text(
                  'Work Description',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                TextFormField(
                  controller: _descCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    hintText: 'Describe the issue or task...',
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty)
                      ? 'Please add a short work description'
                      : null,
                ),
                const SizedBox(height: 16),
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
                  height: 180,
                  width: double.infinity,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Stack(
                    children: [
                      FlutterMap(
                        mapController: _mapController,
                        options: MapOptions(
                          initialCenter: _selectedLatLng,
                          initialZoom: 13.5,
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
                            '(${_selectedLatLng.latitude.toStringAsFixed(4)}, ${_selectedLatLng.longitude.toStringAsFixed(4)})',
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
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: () {
                    setState(() => _photoName = 'outlet_issue_photo.jpg');
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Photo attached: outlet_issue_photo.jpg'),
                      ),
                    );
                  },
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.primaryTint,
                  ),
                  icon: const Icon(Icons.photo_camera_outlined, size: 19),
                  label: Text(
                    _photoName ?? 'Attach Work Photo (Optional)',
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Booking Summary (Cash on Completion)',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Estimated Service ($_estimatedHours hrs × PKR ${w.hourlyRate})',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textMuted,
                            ),
                          ),
                          Text(
                            _formatPkr(_estimatedTotal),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const Divider(height: 20, color: AppColors.border),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Estimated Total',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            _formatPkr(_estimatedTotal),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: AppColors.primary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: _submitting ? null : _sendRequest,
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: _submitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Send Request'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
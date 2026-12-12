import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../models/hunar_models.dart';

class HunarFirestoreService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;

  String get currentUserId => _auth.currentUser?.uid ?? 'demo_customer_1';
  String get currentUserEmail =>
      _auth.currentUser?.email ?? 'sana.tariq@gmail.com';
  String get currentUserName {
    final display = _auth.currentUser?.displayName;
    if (display != null && display.trim().isNotEmpty) return display.trim();
    return currentUserEmail.split('@').first;
  }

  /// Seeds initial workers, categories, verifications, and reports only if empty.
  Future<void> seedInitialDataIfNeeded() async {
    final workersSnap = await _db.collection('workers').limit(1).get();
    if (workersSnap.docs.isEmpty) {
      final batch = _db.batch();
      final initialWorkers = [
        {
          'name': 'Ahmed Khan',
          'category': 'Electrician',
          'distanceKm': 1.2,
          'rating': 4.9,
          'reviewsCount': 142,
          'hourlyRate': 800,
          'experienceYears': 8,
          'area': 'Wah Cantt, Pakistan',
          'isVerified': true,
          'isAvailable': true,
          'isOnline': true,
          'radiusKm': 10,
          'about':
              'CNIC & police-verified residential electrician serving The Mall, Lalazar, and Officers Colony in Wah Cantt.',
          'skills': [
            'Circuit Breaker Repair',
            'UPS & Inverter Setup',
            'Lighting Installation',
            'Outlet & Wiring',
          ],
          'portfolioTitles': ['Panel Upgrade', 'LED Ceiling', 'UPS Wiring'],
        },
        {
          'name': 'Usman Ali',
          'category': 'Plumber',
          'distanceKm': 1.6,
          'rating': 4.8,
          'reviewsCount': 96,
          'hourlyRate': 700,
          'experienceYears': 6,
          'area': 'Wah Cantt, Pakistan',
          'isVerified': true,
          'isAvailable': true,
          'isOnline': true,
          'radiusKm': 8,
          'about':
              'Experienced residential plumber handling concealed pipe leakages, geyser installations, and water motor repairs.',
          'skills': [
            'Pipe Leak Repair',
            'Geyser Installation',
            'Water Motor Fix',
            'Sanitary Fittings',
          ],
          'portfolioTitles': ['Geyser Setup', 'Main Line Fix', 'Bath Fitting'],
        },
        {
          'name': 'Hamza Malik',
          'category': 'Carpenter',
          'distanceKm': 2.1,
          'rating': 4.9,
          'reviewsCount': 118,
          'hourlyRate': 900,
          'experienceYears': 9,
          'area': 'Wah Cantt, Pakistan',
          'isVerified': true,
          'isAvailable': true,
          'isOnline': true,
          'radiusKm': 12,
          'about':
              'Custom woodwork, door lock alignment, kitchen cabinet hinges, and modular wardrobe repair.',
          'skills': [
            'Door & Lock Repair',
            'Kitchen Cabinets',
            'Wardrobe Fitting',
            'Furniture Polish',
          ],
          'portfolioTitles': ['Kitchen Woodwork', 'Main Door', 'Wall Shelves'],
        },
        {
          'name': 'Tariq Mahmood',
          'category': 'AC Technician',
          'distanceKm': 2.5,
          'rating': 4.7,
          'reviewsCount': 74,
          'hourlyRate': 1000,
          'experienceYears': 7,
          'area': 'Wah Cantt, Pakistan',
          'isVerified': true,
          'isAvailable': true,
          'isOnline': true,
          'radiusKm': 10,
          'about':
              'Split & inverter AC servicing, gas refilling, PCB diagnostics, and seasonal maintenance.',
          'skills': [
            'AC Service & Wash',
            'Gas Refilling',
            'Inverter Repair',
            'Copper Piping',
          ],
          'portfolioTitles': ['Inverter Service', 'Gas Top-Up', 'Indoor Mount'],
        },
      ];

      for (final w in initialWorkers) {
        final doc = _db.collection('workers').doc();
        batch.set(doc, {...w, 'createdAt': FieldValue.serverTimestamp()});
      }
      await batch.commit();
    }

    final catsSnap = await _db.collection('categories').limit(1).get();
    if (catsSnap.docs.isEmpty) {
      final batch = _db.batch();
      for (final c in kServiceCategories) {
        final doc = _db.collection('categories').doc(c.name);
        batch.set(doc, {
          'name': c.name,
          'proCount': c.proCount,
        });
      }
      await batch.commit();
    }
  }

  /// Live stream of all workers from Firestore.
  Stream<List<WorkerItem>> watchWorkers() {
    return _db.collection('workers').snapshots().map((snap) {
      return snap.docs.map((doc) {
        final d = doc.data();
        final rawSkills = d['skills'];
        final rawPortfolio = d['portfolioTitles'];
        return WorkerItem(
          id: doc.id,
          name: (d['name'] as String?) ?? 'Skilled Worker',
          category: (d['category'] as String?) ?? 'Electrician',
          distanceKm: ((d['distanceKm'] as num?) ?? 2.0).toDouble(),
          rating: ((d['rating'] as num?) ?? 4.5).toDouble(),
          reviewsCount: ((d['reviewsCount'] as num?) ?? 0).toInt(),
          hourlyRate: ((d['hourlyRate'] as num?) ?? 800).toInt(),
          experienceYears: ((d['experienceYears'] as num?) ?? 2).toInt(),
          area: (d['area'] as String?) ?? 'Wah Cantt, Pakistan',
          isVerified: (d['isVerified'] as bool?) ?? false,
          isAvailable: (d['isAvailable'] as bool?) ?? true,
          about: (d['about'] as String?) ?? 'Verified local service provider.',
          skills: rawSkills is List
              ? rawSkills.map((e) => e.toString()).toList()
              : const ['General Service'],
          portfolioTitles: rawPortfolio is List
              ? rawPortfolio.map((e) => e.toString()).toList()
              : const ['Recent Job'],
        );
      }).toList();
    });
  }

  /// Live stream of bookings for the current customer.
  Stream<List<BookingItem>> watchCustomerBookings() {
    return _db
        .collection('bookings')
        .where('customerId', isEqualTo: currentUserId)
        .snapshots()
        .map((snap) {
      final list = snap.docs.map((doc) {
        final d = doc.data();
        final amount = ((d['estimatedTotalPkr'] as num?) ?? 1000).toInt();
        final dateStr = (d['date'] as String?) ?? '';
        final timeStr = (d['time'] as String?) ?? '';
        return BookingItem(
          id: doc.id,
          workerName: (d['workerName'] as String?) ?? 'Worker',
          category: (d['category'] as String?) ?? 'Service',
          scheduleText: '$dateStr $timeStr · PKR $amount',
          amountPkr: amount,
          status: (d['status'] as String?) ?? 'Pending',
          isPaid: (d['isPaid'] as bool?) ?? false,
          userRating: (d['userRating'] as num?)?.toDouble(),
        );
      }).toList();
      return list;
    });
  }

  /// Creates a notification document in Firestore.
  Future<void> createNotification({
    required String targetUserId,
    required String title,
    required String body,
    String type = 'booking',
    String? workerName,
  }) async {
    await _db.collection('notifications').add({
      'targetUserId': targetUserId,
      if (workerName != null && workerName.trim().isNotEmpty)
        'workerName': workerName.trim(),
      'title': title,
      'body': body,
      'type': type,
      'isRead': false,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  /// Marks a booking as paid and notifies the customer.
  Future<void> markBookingPaid(
      String bookingId, String workerName, int amount) async {
    await _db.collection('bookings').doc(bookingId).update({
      'isPaid': true,
      'paidAt': FieldValue.serverTimestamp(),
    });
    await createNotification(
      targetUserId: currentUserId,
      title: 'Payment Recorded',
      body: 'Marked PKR $amount cash payment for $workerName as paid.',
      type: 'payment',
    );
  }

  /// Submits a 1-5 star rating and recalculates worker average rating in Firestore.
  Future<void> submitBookingRating({
    required String bookingId,
    required String workerName,
    required int stars,
  }) async {
    await _db.collection('bookings').doc(bookingId).update({
      'userRating': stars.toDouble(),
      'ratedAt': FieldValue.serverTimestamp(),
    });

    final workerQuery = await _db
        .collection('workers')
        .where('name', isEqualTo: workerName)
        .limit(1)
        .get();
    if (workerQuery.docs.isNotEmpty) {
      final wDoc = workerQuery.docs.first;
      final data = wDoc.data();
      final oldRating = ((data['rating'] as num?) ?? 5.0).toDouble();
      final oldCount = ((data['reviewsCount'] as num?) ?? 0).toInt();
      final newCount = oldCount + 1;
      final newRating = ((oldRating * oldCount) + stars) / newCount;
      await wDoc.reference.update({
        'rating': double.parse(newRating.toStringAsFixed(1)),
        'reviewsCount': newCount,
      });
    }

    final userWorkerQuery = await _db
        .collection('users')
        .where('role', isEqualTo: 'worker')
        .where('name', isEqualTo: workerName)
        .limit(1)
        .get();
    if (userWorkerQuery.docs.isNotEmpty) {
      final uDoc = userWorkerQuery.docs.first;
      final data = uDoc.data();
      final oldRating = ((data['rating'] as num?) ?? 5.0).toDouble();
      final oldCount = ((data['reviewsCount'] as num?) ?? 0).toInt();
      final newCount = oldCount + 1;
      final newRating = ((oldRating * oldCount) + stars) / newCount;
      await uDoc.reference.update({
        'rating': double.parse(newRating.toStringAsFixed(1)),
        'reviewsCount': newCount,
      });
    }
  }
}
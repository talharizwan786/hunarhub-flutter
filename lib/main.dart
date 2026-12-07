import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const HunarHubTestApp());
}

class HunarHubTestApp extends StatelessWidget {
  const HunarHubTestApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HunarHub DB Check',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const FirestoreTestScreen(),
    );
  }
}

class FirestoreTestScreen extends StatefulWidget {
  const FirestoreTestScreen({super.key});

  @override
  State<FirestoreTestScreen> createState() => _FirestoreTestScreenState();
}

class _FirestoreTestScreenState extends State<FirestoreTestScreen> {
  String _status = 'Tap the button to test Cloud Firestore connection.';
  bool _isLoading = false;

  Future<void> _testFirestoreConnection() async {
    setState(() {
      _isLoading = true;
      _status = 'Writing test document to Firestore...';
    });

    try {
      final docRef = await FirebaseFirestore.instance
          .collection('connection_tests')
          .add({
        'app': 'HunarHub',
        'testedAt': FieldValue.serverTimestamp(),
      });

      setState(() {
        _status = 'Connected! Document created with ID:\n${docRef.id}';
      });
    } catch (e) {
      setState(() {
        _status = 'Connection failed:\n$e';
      });
    } finally {
      setState(() {
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('HunarHub - Firestore Check')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _status,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _isLoading ? null : _testFirestoreConnection,
              child: Text(_isLoading ? 'Testing...' : 'Test Firestore Write'),
            ),
          ],
        ),
      ),
    );
  }
}
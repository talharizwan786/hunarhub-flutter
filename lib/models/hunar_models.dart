import 'package:flutter/material.dart';

class ServiceCategory {
  final String name;
  final IconData icon;
  final int proCount;

  const ServiceCategory({
    required this.name,
    required this.icon,
    required this.proCount,
  });
}

class WorkerItem {
  final String id;
  final String name;
  final String category;
  final double distanceKm;
  final double rating;
  final int reviewsCount;
  final int hourlyRate;
  final int experienceYears;
  final String area;
  final bool isVerified;
  final bool isAvailable;
  final String about;
  final List<String> skills;
  final List<String> portfolioTitles;

  const WorkerItem({
    required this.id,
    required this.name,
    required this.category,
    required this.distanceKm,
    required this.rating,
    required this.reviewsCount,
    required this.hourlyRate,
    required this.experienceYears,
    required this.area,
    this.isVerified = true,
    this.isAvailable = true,
    required this.about,
    required this.skills,
    this.portfolioTitles = const <String>[],
  });
}

class BookingItem {
  final String id;
  final String workerName;
  final String category;
  final String scheduleText;
  final int amountPkr;
  String status;
  bool isPaid;
  double? userRating;

  BookingItem({
    required this.id,
    required this.workerName,
    required this.category,
    required this.scheduleText,
    required this.amountPkr,
    required this.status,
    this.isPaid = false,
    this.userRating,
  });
}

class ChatMessageItem {
  final String id;
  final String text;
  final String timeLabel;
  final bool isMe;
  final bool isRead;

  const ChatMessageItem({
    required this.id,
    required this.text,
    required this.timeLabel,
    required this.isMe,
    this.isRead = true,
  });
}

class WorkerJobRequest {
  final String id;
  final String customerName;
  final String serviceTitle;
  final String scheduleText;
  final String locationText;
  final String description;
  final int amountPkr;
  String status;

  WorkerJobRequest({
    required this.id,
    required this.customerName,
    required this.serviceTitle,
    required this.scheduleText,
    required this.locationText,
    required this.description,
    required this.amountPkr,
    this.status = 'Pending',
  });
}

const List<ServiceCategory> kServiceCategories = [
  ServiceCategory(name: 'Electrician', icon: Icons.bolt_rounded, proCount: 64),
  ServiceCategory(name: 'Plumber', icon: Icons.plumbing_rounded, proCount: 48),
  ServiceCategory(name: 'Carpenter', icon: Icons.carpenter_rounded, proCount: 35),
  ServiceCategory(name: 'AC Technician', icon: Icons.ac_unit_rounded, proCount: 38),
  ServiceCategory(name: 'Tutor', icon: Icons.school_outlined, proCount: 52),
  ServiceCategory(name: 'Painter', icon: Icons.format_paint_outlined, proCount: 29),
];

const List<WorkerItem> kSampleWorkers = <WorkerItem>[];
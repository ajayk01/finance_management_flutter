import 'package:flutter/material.dart';

/// Full-page wrapper (app bar + input styling) for the secure details forms
/// opened from More Options.
class SecureFormPage extends StatelessWidget {
  const SecureFormPage({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(inputDecorationTheme: secureInputTheme),
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F8),
        appBar: AppBar(
          backgroundColor: Colors.white,
          foregroundColor: const Color(0xFF1E293B),
          elevation: 0,
          centerTitle: true,
          title: Text(title,
              style:
                  const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        ),
        body: child,
      ),
    );
  }
}

final _border = OutlineInputBorder(
  borderRadius: BorderRadius.circular(14),
  borderSide: BorderSide(color: Colors.grey.shade200),
);

/// Same input look as the Credit Card Actions forms.
final secureInputTheme = InputDecorationTheme(
  filled: true,
  fillColor: Colors.white,
  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
  border: _border,
  enabledBorder: _border,
  focusedBorder: _border.copyWith(
      borderSide: const BorderSide(color: Color(0xFF1E293B), width: 1.5)),
  errorBorder:
      _border.copyWith(borderSide: const BorderSide(color: Color(0xFFEF4444))),
);

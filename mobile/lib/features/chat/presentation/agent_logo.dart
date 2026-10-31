import 'package:flutter/material.dart';

class AgentLogo extends StatelessWidget {
  final String provider;
  final double size;
  const AgentLogo({super.key, required this.provider, this.size = 36});

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/agents/$provider.png',
    width: size,
    height: size,
    fit: BoxFit.contain,
    excludeFromSemantics: true,
  );
}

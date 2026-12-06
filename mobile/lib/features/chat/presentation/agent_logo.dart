import 'package:flutter/material.dart';

class AgentLogo extends StatelessWidget {
  final String provider;
  final double size;
  const AgentLogo({super.key, required this.provider, this.size = 36});

  @override
  Widget build(BuildContext context) => provider == 'pi'
      ? ExcludeSemantics(
          child: SizedBox(
            key: const ValueKey('pi-agent-logo'),
            width: size,
            height: size,
            child: FittedBox(
              child: Text(
                'π',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: size,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        )
      : Image.asset(
          'assets/agents/$provider.png',
          width: size,
          height: size,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
        );
}

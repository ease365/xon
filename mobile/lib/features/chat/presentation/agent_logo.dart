import 'package:flutter/material.dart';

class AgentLogo extends StatelessWidget {
  final String provider;
  final double size;
  const AgentLogo({super.key, required this.provider, this.size = 36});

  @override
  Widget build(BuildContext context) => provider == 'pi' || provider == 'trae'
      ? ExcludeSemantics(
          child: SizedBox(
            key: ValueKey('$provider-agent-logo'),
            width: size,
            height: size,
            child: FittedBox(
              child: Text(
                provider == 'pi' ? 'π' : 'T',
                style: TextStyle(
                  color: provider == 'pi'
                      ? Colors.black
                      : const Color(0xff176b49),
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

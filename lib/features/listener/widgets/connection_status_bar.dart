import 'package:flutter/material.dart';
import '../../../core/theme.dart';
import '../../../models/connection_status.dart';
import '../../../widgets/pulse_dot.dart';

class ConnectionStatusBar extends StatelessWidget {
  final ConnectionStatus status;
  final String? message;

  const ConnectionStatusBar({
    super.key,
    required this.status,
    this.message,
  });

  @override
  Widget build(BuildContext context) {
    Color color;
    String label;

    switch (status) {
      case ConnectionStatus.connected:
        color = SBColors.green;
        label = 'Synced';
        break;
      case ConnectionStatus.reconnecting:
        color = SBColors.amber;
        label = 'Reconnecting...';
        break;
      case ConnectionStatus.connecting:
        color = SBColors.blue;
        label = 'Connecting...';
        break;
      default:
        color = SBColors.textTertiary;
        label = 'Disconnected';
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PulseDot(color: color, size: 7),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: SBFonts.dmSans,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: color,
                  ),
                ),
                if (message != null && message!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    message!,
                    style: TextStyle(
                      fontFamily: SBFonts.dmSans,
                      fontSize: 11,
                      color: color.withValues(alpha: 0.9),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

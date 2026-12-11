import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/image_store.dart';
import '../theme/brand.dart';
import '../theme/look.dart';

/// Solid accent per user (names, reply bars); the avatar itself uses the matching gradient.
Color colorForId(int id) => Brand.avatarGradients[id.abs() % Brand.avatarGradients.length][1];
List<Color> gradientForId(int id) => Brand.avatarGradients[id.abs() % Brand.avatarGradients.length];

/// Ember avatar: soft rounded square ("squircle") with a gradient + initials, or the photo.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.id, required this.name, this.url, this.size = 48, this.icon, this.round = false});

  final int id;
  final String name;
  final String? url;
  final double size;
  final IconData? icon;
  /// round (like profile pages) instead of the soft square used in lists
  final bool round;

  String get _initials {
    // only words that start with a letter or digit: "OutlookFX ✅" → "O", not "O✅"
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty && !p.startsWith('@') && RegExp(r'^[\p{L}\p{N}]', unicode: true).hasMatch(p)).toList();
    if (parts.isEmpty) return name.trim().isEmpty ? '?' : name.trim().characters.first;
    final first = parts.first.characters.first;
    final second = parts.length > 1 ? parts[1].characters.first : '';
    return (first + second).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final round = this.round || HushLook.of(context).roundAvatars;
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: gradientForId(id), begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(round ? size / 2 : size * 0.34),
      ),
      child: icon != null
          ? Icon(icon, color: Colors.white, size: size * 0.5)
          : Text(_initials, style: TextStyle(color: Colors.white, fontSize: size * 0.38, fontWeight: FontWeight.w600)),
    );
    if (url == null) return fallback;
    final px = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipRRect(
      borderRadius: BorderRadius.circular(round ? size / 2 : size * 0.34),
      // kept on the phone (a picture's address never changes), so lists open with faces already there
      child: CachedNetworkImage(
        // lists: the server's 256 px avatar (a few KB) instead of the uploaded 1024 px photo
        imageUrl: size <= 96 && url!.contains('/api/media/') && !url!.contains('?') ? '${url!}?v=s' : url!,
        cacheManager: imageStore,
        width: size,
        height: size,
        memCacheWidth: px, // decode only as many pixels as shown: far less memory and work
        fit: BoxFit.cover,
        fadeInDuration: Duration.zero,
        fadeOutDuration: Duration.zero,
        placeholder: (_, __) => fallback,
        errorWidget: (_, __, ___) => fallback,
      ),
    );
  }
}

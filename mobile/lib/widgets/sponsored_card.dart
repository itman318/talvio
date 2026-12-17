import 'package:flutter/material.dart';

import '../theme/brand.dart';
import 'extras.dart';

/// The sponsored post under a big public channel's newest message: marked plainly as an ad, with the
/// advertiser, a short text and one button. "Advertise here" and "No ads with Plus" are shown when
/// those are on for the account.
class SponsoredCard extends StatelessWidget {
  const SponsoredCard({
    super.key,
    required this.ad,
    required this.onOpen,
    this.onAdvertise,
    this.onNoAds,
  });

  /// advertiser, text, button_text
  final Map<String, dynamic> ad;
  final VoidCallback onOpen;
  final VoidCallback? onAdvertise;
  final VoidCallback? onNoAds;

  @override
  Widget build(BuildContext context) {
    final colors = ChatColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final advertiser = '${ad['advertiser'] ?? ''}'.trim();
    final small = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 30),
      visualDensity: VisualDensity.compact,
      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 6, 40, 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      decoration: BoxDecoration(
        color: colors.other,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Brand.primary.withValues(alpha: dark ? 0.35 : 0.18)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: Brand.primary.withValues(alpha: dark ? 0.25 : 0.1), borderRadius: BorderRadius.circular(6)),
            child: const Text('Sponsored', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Brand.primary)),
          ),
          if (advertiser.isNotEmpty) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(advertiser,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: colors.meta)),
            ),
          ],
        ]),
        const SizedBox(height: 6),
        Text('${ad['text'] ?? ''}', style: const TextStyle(fontFamily: Brand.textFont, fontSize: 16, height: 1.35)),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.tonal(
            onPressed: onOpen,
            style: FilledButton.styleFrom(minimumSize: const Size(0, 40), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
            child: Text('${ad['button_text'] ?? 'Open'}', maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        // two small links; on a narrow screen (or large text) the second goes under the first
        Wrap(alignment: WrapAlignment.spaceBetween, children: [
          if (onAdvertise != null) TextButton(style: small, onPressed: onAdvertise, child: const Text('Advertise here')),
          if (onNoAds != null) TextButton(style: small, onPressed: onNoAds, child: const Text('No ads with Plus ⭐')),
        ]),
      ]),
    );
  }
}

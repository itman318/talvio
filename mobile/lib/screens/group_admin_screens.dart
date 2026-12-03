import 'dart:async';

import 'package:just_audio/just_audio.dart';
import 'package:video_player/video_player.dart';

import '../core/services.dart';
import 'channel_screens.dart' show editPostText, postTextLimit;
import '../core/api_client.dart';
import '../widgets/coin_cards.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../models/models.dart';
import '../state/chat_store.dart';
import '../theme/brand.dart';
import '../utils/format.dart';
import '../widgets/avatar.dart';
import '../widgets/extras.dart' show MessageText;
import '../widgets/mascot.dart';
import '../widgets/pebo_stickers.dart';
import '../widgets/premium.dart';
import 'chat_screen.dart';

// ------------------------------------------------------------------ admin rights
const adminRightLabels = <String, (IconData, String)>{
  'change_info': (Icons.edit_rounded, 'Change info, photo & rules'),
  'post_messages': (Icons.campaign_rounded, 'Publish posts'),
  'delete_messages': (Icons.delete_sweep_rounded, 'Delete messages of others'),
  'ban_users': (Icons.person_off_rounded, 'Remove and mute members'),
  'invite_users': (Icons.person_add_alt_1_rounded, 'Add members & invite links'),
  'pin_messages': (Icons.push_pin_rounded, 'Pin messages'),
  'manage_voice_chats': (Icons.graphic_eq_rounded, 'Manage voice chats'),
  'add_admins': (Icons.admin_panel_settings_rounded, 'Add new admins'),
};

/// Ready-made sets of rights.
const _presets = <(String, IconData, Set<String>)>[
  ('Moderator', Icons.shield_rounded, {'delete_messages', 'ban_users', 'pin_messages'}),
  ('Editor', Icons.edit_note_rounded, {'post_messages', 'pin_messages', 'change_info'}),
  ('Full admin', Icons.workspace_premium_rounded, {'change_info', 'post_messages', 'delete_messages', 'ban_users', 'invite_users', 'pin_messages', 'manage_voice_chats'}),
];

/// Make someone an admin or moderator: pick what they may do and an optional title ("Moderator").
/// [allowed]: the rights the person giving them has (an admin can only pass on what they have).
/// Returns (rights, title) or null when cancelled.
Future<(Map<String, bool>, String)?> editAdminRights(BuildContext context,
    {required String name, required bool channel, Map<String, bool>? current, String? title, Map<String, bool>? allowed}) {
  bool ok(String k) => allowed == null || allowed[k] != false;
  final rights = {for (final k in adminRightLabels.keys) k: ok(k) && (current?[k] ?? (k != 'add_admins'))};
  final titleCtl = TextEditingController(text: title ?? '');
  return showModalBottomSheet<(Map<String, bool>, String)>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSt) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Admin rights · $name', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              const Text('They can only do what you switch on here.', style: TextStyle(color: Brand.muted, fontSize: 13)),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final (label, icon, set) in _presets)
                  ActionChip(
                    avatar: Icon(icon, size: 18, color: Brand.primary),
                    label: Text(label),
                    onPressed: () => setSt(() {
                      for (final k in rights.keys) {
                        rights[k] = ok(k) && set.contains(k);
                      }
                      if (titleCtl.text.trim().isEmpty && label != 'Full admin') titleCtl.text = label;
                    }),
                  ),
              ]),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtl,
                maxLength: 24,
                decoration: const InputDecoration(labelText: 'Custom title (optional)', hintText: 'e.g. Moderator', prefixIcon: Icon(Icons.badge_rounded)),
              ),
              for (final e in adminRightLabels.entries)
                if (channel || e.key != 'post_messages')
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    secondary: Icon(e.value.$1, color: ok(e.key) ? null : Brand.muted),
                    title: Text(e.value.$2),
                    subtitle: ok(e.key) ? null : const Text('You don’t have this right', style: TextStyle(fontSize: 12)),
                    value: rights[e.key]!,
                    onChanged: ok(e.key) ? (v) => setSt(() => rights[e.key] = v) : null,
                  ),
              const SizedBox(height: 8),
              AuroraButton(label: 'Save', icon: Icons.check_rounded, onPressed: () => Navigator.pop(ctx, (rights, titleCtl.text.trim()))),
            ]),
          ),
        ),
      ),
    ),
  );
}

/// Mute a member: 1 hour / 1 day / 1 week / 1 year, or lift it. Returns minutes (0 = lift) or null.
Future<int?> pickRestriction(BuildContext context, {required String name, required bool restricted}) {
  return showModalBottomSheet<int>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Align(alignment: Alignment.centerLeft, child: Text('Mute $name in this group', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
        ),
        for (final (m, label) in const [(60, 'For 1 hour'), (1440, 'For 1 day'), (10080, 'For 1 week'), (525600, 'For 1 year')])
          ListTile(leading: const Icon(Icons.volume_off_rounded), title: Text(label), onTap: () => Navigator.pop(ctx, m)),
        if (restricted)
          ListTile(leading: const Icon(Icons.volume_up_rounded, color: Brand.accent), title: const Text('Unmute now'), onTap: () => Navigator.pop(ctx, 0)),
      ]),
    ),
  );
}

// ------------------------------------------------------------------ recent actions
class RecentActionsScreen extends StatefulWidget {
  const RecentActionsScreen({super.key, required this.chat});
  final Chat chat;

  @override
  State<RecentActionsScreen> createState() => _RecentActionsScreenState();
}

class _RecentActionsScreenState extends State<RecentActionsScreen> {
  final List<Map<String, dynamic>> _events = [];
  bool _loading = true;
  bool _more = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final before = _events.isEmpty ? null : (_events.last['id'] as num).toInt();
      final r = await context.read<ChatStore>().chatEvents(widget.chat.id, before: before);
      if (!mounted) return;
      setState(() {
        _events.addAll(r);
        _more = r.length >= 100;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        showError(context, e);
      }
    }
  }

  static String _name(dynamic u) => u is Map ? AppUser.fromJson(Map<String, dynamic>.from(u)).name : 'Someone';

  static String _ruleLabel(dynamic rule) => switch ('$rule') {
        'no_links' => 'link',
        'banned_word' => 'banned word',
        'flood' => 'flooding',
        'no_forwards' => 'forwarded message',
        'mentions' => 'too many mentions',
        _ => 'rule',
      };

  (IconData, Color, String) _describe(Map<String, dynamic> e) {
    final d = (e['details'] as Map?) ?? const {};
    final who = e['actor'] is Map ? _name(e['actor']) : '${d['by'] ?? 'Someone'}';
    final target = _name(e['target']);
    switch (e['action']) {
      case 'member_joined':
        return (Icons.login_rounded, Brand.green, '$who joined');
      case 'member_added':
        return (Icons.person_add_alt_1_rounded, Brand.green, '$who added $target');
      case 'member_left':
        return (Icons.logout_rounded, Brand.muted, '$target left');
      case 'member_removed':
        return (Icons.person_remove_rounded, Colors.red, '$who removed $target');
      case 'member_restricted':
        final m = (d['minutes'] as num?)?.toInt() ?? 0;
        final span = m >= 525600 ? '1 year' : m >= 10080 ? '1 week' : m >= 1440 ? '1 day' : '1 hour';
        return (Icons.volume_off_rounded, Brand.amber, '$who muted $target for $span');
      case 'member_unrestricted':
        return (Icons.volume_up_rounded, Brand.accent, '$who unmuted $target');
      case 'admin_set':
        final t = '${d['title'] ?? ''}';
        return (Icons.admin_panel_settings_rounded, Brand.violet, '$who made $target an admin${t.isEmpty ? '' : ' ($t)'}');
      case 'admin_removed':
        return (Icons.remove_moderator_rounded, Brand.muted, '$who removed admin rights of $target');
      case 'message_deleted':
        final text = '${d['text'] ?? ''}';
        return (Icons.delete_rounded, Colors.red, '$who deleted a message from $target${text.isEmpty ? '' : ': “$text”'}');
      case 'history_cleared':
        return (Icons.cleaning_services_rounded, Colors.red, '$who cleared the history for everyone');
      case 'message_pinned':
        return (Icons.push_pin_rounded, Brand.sky, '$who pinned a message');
      case 'photo_changed':
        return (Icons.photo_camera_rounded, Brand.sky, '$who changed the photo');
      case 'photo_removed':
        return (Icons.hide_image_rounded, Brand.muted, '$who removed the photo');
      case 'info_changed':
        final t = d['title'];
        return (Icons.edit_rounded, Brand.sky, t != null ? '$who renamed it to “$t”' : '$who changed the info');
      case 'settings_changed':
        final f = ((d['fields'] as List?) ?? const []).map((x) => '$x'.replaceAll('_', ' ')).join(', ');
        return (Icons.tune_rounded, Brand.violet, '$who changed settings${f.isEmpty ? '' : ': $f'}');
      case 'post_approved':
        return (Icons.check_circle_rounded, Brand.green, '$who published a post by $target');
      case 'post_returned':
        return (Icons.edit_note_rounded, Brand.amber, '$who returned a post by $target for changes');
      case 'post_declined':
        return (Icons.cancel_rounded, Colors.red, '$who declined a post by $target');
      case 'member_unbanned':
        return (Icons.person_add_alt_rounded, Brand.green, '$who let $target join again');
      case 'guard_blocked':
        return (Icons.shield_rounded, Brand.amber, '🛡 Guard stopped a message from $target · ${_ruleLabel(d['rule'])}');
      case 'guard_muted':
        return (Icons.shield_rounded, Colors.red, '🛡 Guard muted $target for 24 hours (3 warnings)');
      case 'guard_removed':
        return (Icons.shield_rounded, Colors.red, '🛡 Guard removed $target (3 warnings)');
      case 'raid_shield':
        return (Icons.shield_rounded, Brand.violet, '🛡 Raid shield: ${d['joins'] ?? 'many'} joins in a minute — human check turned on');
      default:
        return (Icons.history_rounded, Brand.muted, '$who: ${e['action']}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final fmt = DateFormat('d MMM, HH:mm');
    return Scaffold(
      appBar: AppBar(title: const Text('Recent actions')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _events.isEmpty
              ? const EmptyState(tali: 'think', title: 'Nothing yet', subtitle: 'What admins and members do here (joins, removals, deleted messages, setting changes) shows up here.')
              : NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (_more && !_loading && n.metrics.extentAfter < 200) {
                      _loading = true;
                      _load();
                    }
                    return false;
                  },
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: _events.length,
                    separatorBuilder: (_, __) => const Divider(height: 1, indent: 64),
                    itemBuilder: (_, i) {
                      final e = _events[i];
                      final (icon, color, text) = _describe(e);
                      return ListTile(
                        leading: CircleAvatar(backgroundColor: color.withValues(alpha: 0.14), child: Icon(icon, color: color, size: 20)),
                        title: Text(text, style: const TextStyle(fontSize: 14.5)),
                        subtitle: Text(fmt.format(DateTime.parse('${e['created_at']}').toLocal())),
                      );
                    },
                  ),
                ),
    );
  }
}

// ------------------------------------------------------------------ post queue (channels)
class PostQueueScreen extends StatefulWidget {
  const PostQueueScreen({super.key, required this.chat});
  final Chat chat;

  @override
  State<PostQueueScreen> createState() => _PostQueueScreenState();
}

String _draftStatus(Object? status) => switch (status) {
  'returned' => 'Changes requested',
  'declined' => 'Declined',
  _ => 'Awaiting approval',
};

String? _draftAuthor(Map<String, dynamic> draft) => draft['author'] is Map
    ? AppUser.fromJson(Map<String, dynamic>.from(draft['author'] as Map)).name
    : null;

class _PostQueueScreenState extends State<PostQueueScreen> {
  List<Map<String, dynamic>>? _posts;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await context.read<ChatStore>().postQueue(widget.chat.id);
      final posts = (data['posts'] as List).map((p) => Map<String, dynamic>.from(p as Map)).toList();
      if (mounted) setState(() { _posts = posts; _loadFailed = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadFailed = true);
      showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final posts = _posts;
    final date = DateFormat('d MMM, HH:mm');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Drafts & approvals'),
        actions: [IconButton(tooltip: 'Refresh drafts', onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: posts == null
          ? Center(child: _loadFailed
              ? TextButton(onPressed: _load, child: const Text('Retry loading drafts'))
              : const CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(12),
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  if (posts.isEmpty)
                    const EmptyState(tali: 'cool', title: 'All clear', subtitle: 'Channel drafts and posts awaiting approval appear here.'),
                  for (final p in posts)
                    Card(
                      child: ListTile(
                        leading: Icon(p['has_media'] == true ? Icons.attachment_rounded : Icons.article_outlined),
                        title: Text('${p['text']}'.isEmpty ? 'Post with no caption' : '${p['text']}',
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text([
                          if (_draftAuthor(p) case final String author) author,
                          _draftStatus(p['status']),
                          date.format(DateTime.parse('${p['created_at']}').toLocal()),
                        ].join(' · ')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await Navigator.push<void>(context, MaterialPageRoute(builder: (_) =>
                            _QueuedPostScreen(chatId: widget.chat.id, id: (p['id'] as num).toInt())));
                          if (mounted) await _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _QueuedPostScreen extends StatefulWidget {
  const _QueuedPostScreen({required this.chatId, required this.id});
  final int chatId;
  final int id;

  @override
  State<_QueuedPostScreen> createState() => _QueuedPostScreenState();
}

class _QueuedPostScreenState extends State<_QueuedPostScreen> {
  Map<String, dynamic>? _post;
  bool _loadFailed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final post = await context.read<ChatStore>().previewQueued(widget.chatId, widget.id);
      if (mounted) setState(() { _post = post; _loadFailed = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() { _post = null; _loadFailed = true; });
      showError(context, e);
    }
  }

  Future<void> _act(String action, Map<String, dynamic> p) async {
    if (_busy) return;
    final store = context.read<ChatStore>();
    final chatId = widget.chatId;
    final id = widget.id;
    final revision = (p['revision'] as num).toInt();
    setState(() => _busy = true);
    try {
      if (action == 'publish') {
        if (!await confirm(context, 'Publish this post?', 'Subscribers will be able to see it.', ok: 'Publish') || !mounted) return;
        await store.publishQueued(chatId, id, revision: revision);
      } else if (action == 'delete') {
        if (!await confirm(context, 'Delete this draft?', 'The draft will be removed.', ok: 'Delete', danger: true) || !mounted) return;
        await store.deleteQueued(chatId, id);
      } else if (action == 'resubmit') {
        final type = p['type'];
        String? text;
        final editable = ['text', 'poll', 'image', 'video', 'file', 'voice', 'gif'].contains(type);
        if (editable) {
          text = await editPostText(context, title: 'Revise draft', text: '${p['text'] ?? ''}',
            action: 'Resubmit', maxLength: postTextLimit(type), requiredText: type == 'text' || type == 'poll');
          if (text == null) return;
        } else if (!await confirm(context, 'Resubmit this draft?', 'It will go back to the approval queue.', ok: 'Resubmit')) {
          return;
        }
        if (!mounted) return;
        await store.reviseQueued(chatId, id, revision, text);
      } else {
        final returned = action == 'returned';
        final reason = await editPostText(context, title: returned ? 'Return for changes' : 'Decline post',
          text: '', action: returned ? 'Return' : 'Decline', maxLength: 500, requiredText: true);
        if (reason == null || !mounted) return;
        await store.reviewQueued(chatId, id, revision, action, reason);
      }
      if (!mounted) return;
      showInfo(context, switch (action) {
        'publish' => 'Published',
        'delete' => 'Draft deleted',
        'resubmit' => 'Resubmitted for approval',
        'returned' => 'Returned for changes',
        _ => 'Declined',
      });
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        showError(context, e);
        await _load();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _post;
    return Scaffold(
      appBar: AppBar(title: const Text('Post preview')),
      body: p == null
          ? Center(child: _loadFailed
              ? TextButton(onPressed: _load, child: const Text('Retry loading preview'))
              : const CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text([if (_draftAuthor(p) case final String author) author, _draftStatus(p['status']), if (p['silent'] == true) 'Silent post'].join(' · ')),
                if (p['review_reason'] case final String reason) ...[
                  const SizedBox(height: 8),
                  SelectableText('Reviewer’s reason: $reason'),
                ],
                const SizedBox(height: 16),
                if (p['media'] case final Map media)
                  _DraftAttachment(key: ValueKey(media['url']), media: Map<String, dynamic>.from(media)),
                if ('${p['text'] ?? ''}'.isNotEmpty)
                  SelectionArea(child: MessageText('${p['text']}', preview: true)),
                if (p['poll'] case final Map poll) ...[
                  for (final option in (poll['options'] as List? ?? const []))
                    Padding(padding: const EdgeInsets.only(top: 6), child: Text('• $option')),
                  if (poll['quiz'] == true && poll['correct_option'] is int)
                    Text('Correct answer: option ${(poll['correct_option'] as int) + 1}'),
                  if ('${poll['explanation'] ?? ''}'.isNotEmpty) SelectableText('${poll['explanation']}'),
                  Text([if (poll['quiz'] == true) 'Quiz', if (poll['anonymous'] == true) 'Anonymous',
                    if (poll['multiple'] == true) 'Multiple answers', if (poll['close_in_sec'] != null) 'Closes after ${poll['close_in_sec']} s'].join(' · ')),
                ],
                if (p['meta'] case final Map meta) ..._draftDetails(meta),
                if (p['reply_to_id'] != null) Text('Reply to message #${p['reply_to_id']}'),
                for (final row in (p['buttons'] as List? ?? const []))
                  Wrap(spacing: 8, children: [
                    for (final button in row as List)
                      Chip(label: Text('${button['text'] ?? 'Button'}')),
                  ]),
                for (final row in (p['buttons'] as List? ?? const []))
                  for (final button in row as List)
                    if (button['url'] != null || button['copy_text'] != null || button['action'] != null)
                      SelectableText('${button['text']}: ${button['url'] ?? button['copy_text'] ?? button['action']}'),
                const SizedBox(height: 20),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  if (p['status'] == 'pending' && p['can_publish'] == true) ...[
                    FilledButton.icon(onPressed: _busy ? null : () => _act('publish', p),
                      icon: const Icon(Icons.send_rounded), label: const Text('Publish')),
                    OutlinedButton(onPressed: _busy ? null : () => _act('returned', p),
                      child: const Text('Return for changes')),
                    TextButton(onPressed: _busy ? null : () => _act('declined', p), child: const Text('Decline')),
                  ],
                  if (p['mine'] == true) ...[
                    if (p['status'] != 'pending')
                      FilledButton(onPressed: _busy ? null : () => _act('resubmit', p), child: const Text('Revise & resubmit')),
                    TextButton(onPressed: _busy ? null : () => _act('delete', p), child: const Text('Delete draft')),
                  ],
                ]),
              ],
            ),
    );
  }
}

List<Widget> _draftDetails(Map meta) => [
  if (meta['location'] case final Map place)
    SelectableText('Location: ${place['title'] ?? ''} (${place['lat']}, ${place['lng']})'),
  if (meta['contact'] case final Map contact)
    SelectableText([contact['name'], contact['phone'], contact['email']].whereType<String>().join('\n')),
  if (meta['gif'] case final Map gif)
    _DraftGif(url: '${gif['url'] ?? ''}'),
  if (meta['sticker'] case final Map sticker)
    if (taviPoseByName(sticker['tavi'] as String?) case final TaviPose pose)
      TaviMascot(pose: pose, animate: false)
    else if (peboPoseByName('${sticker['anim'] ?? ''}') case final PeboPose pose)
      PeboSticker(pose: pose, animate: false)
    else
      Text('${sticker['emoji'] ?? ''} ${sticker['pack_title'] ?? 'Sticker'}'),
  if (meta['crypto'] case final Map card)
    SelectableText('Wallet card: ${card['amount']} ${card['symbol']} · ${card['network']}\n${card['to']}'),
];

class _DraftGif extends StatefulWidget {
  const _DraftGif({required this.url});
  final String url;

  @override
  State<_DraftGif> createState() => _DraftGifState();
}

class _DraftGifState extends State<_DraftGif> {
  bool _load = false;

  @override
  Widget build(BuildContext context) {
    // GIFs are external content. Only fetch from the app's supported provider
    // when the reviewer asks, with no Hushavia credentials.
    final safe = RegExp(r'^https://(media[0-9]*\.tenor\.com|c\.tenor\.com)/').hasMatch(widget.url);
    if (!safe) return const Text('GIF preview unavailable');
    if (!_load) {
      return Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton(onPressed: () => setState(() => _load = true), child: const Text('Load GIF preview')),
      );
    }
    return Image.network(
      widget.url, height: 200, fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) => const Text('GIF preview unavailable'),
    );
  }
}

class _DraftAttachment extends StatefulWidget {
  const _DraftAttachment({super.key, required this.media});
  final Map<String, dynamic> media;

  @override
  State<_DraftAttachment> createState() => _DraftAttachmentState();
}

class _DraftAttachmentState extends State<_DraftAttachment> {
  ImageProvider? _image;
  VideoPlayerController? _video;
  AudioPlayer? _audio;
  bool _busy = false;

  @override
  void dispose() {
    _image?.evict();
    _video?.dispose();
    _audio?.dispose();
    super.dispose();
  }

  Uri? get _uri {
    final path = '${widget.media['url']}';
    if (!RegExp(r'^/api/chats/[0-9]+/queue/[0-9]+/media\?revision=[0-9]+$').hasMatch(path)) return null;
    return Uri.parse(AppConfig.absolute(path));
  }

  Future<void> _play(Uri uri, bool video) async {
    if (_busy) return;
    final headers = context.read<AppServices>().api.authHeaders;
    setState(() => _busy = true);
    try {
      if (video) {
        final controller = _video ??= VideoPlayerController.networkUrl(uri, httpHeaders: headers);
        if (!controller.value.isInitialized) await controller.initialize().timeout(const Duration(seconds: 20));
        if (!mounted) return;
        if (controller.value.isPlaying) {
          await controller.pause();
        } else {
          if (controller.value.isCompleted) await controller.seekTo(Duration.zero);
          await controller.play();
        }
      } else {
        final player = _audio ??= AudioPlayer();
        if (player.audioSource == null) await player.setUrl(uri.toString(), headers: headers).timeout(const Duration(seconds: 20));
        if (!mounted) return;
        if (player.playing && player.processingState != ProcessingState.completed) {
          await player.pause();
        } else {
          if (player.processingState == ProcessingState.completed) await player.seek(Duration.zero);
          unawaited(player.play().catchError((Object e) { if (mounted) showError(context, e); }));
        }
      }
    } catch (e) {
      if (mounted) {
        if (video) {
          unawaited(_video?.dispose());
          _video = null;
        } else {
          unawaited(_audio?.dispose());
          _audio = null;
        }
        showError(context, e);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = widget.media;
    final uri = _uri;
    final mime = '${media['mime']}';
    final inline = media['inline'] == true && uri != null;
    final video = mime.startsWith('video/');
    final controller = _video;
    if (inline && mime.startsWith('image/')) {
      final photo = uri.replace(queryParameters: {...uri.queryParameters, 'v': 'p'});
      final image = _image ??= ResizeImage(
        NetworkImage(photo.toString(), headers: context.read<AppServices>().api.authHeaders),
        width: 1200, height: 1200, policy: ResizeImagePolicy.fit,
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: SizedBox(height: 280, child: InteractiveViewer(
          child: Image(image: image, fit: BoxFit.contain, errorBuilder: (context, error, stackTrace) => const Center(child: Text('Image unavailable'))),
        )),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.attachment_rounded),
        title: Text('${media['name'] ?? 'Attachment'}'),
        subtitle: Text(inline ? mime : '$mime · preview unavailable'),
      ),
      if (inline && (video || mime.startsWith('audio/')))
        OutlinedButton(
          onPressed: _busy ? null : () => _play(uri, video),
          child: Text(_busy ? 'Loading…' : video ? 'Play / pause video' : 'Play / pause audio'),
        ),
      if (controller != null && controller.value.isInitialized) ...[
        AspectRatio(aspectRatio: controller.value.aspectRatio, child: VideoPlayer(controller)),
        VideoProgressIndicator(controller, allowScrubbing: true),
      ],
      const SizedBox(height: 12),
    ]);
  }
}

// ------------------------------------------------------------------ reactions setting
Future<void> editAllowedReactions(BuildContext context, Chat chat) async {
  final store = context.read<ChatStore>();
  final all = ChatStore.reactionEmojis;
  var mode = chat.allowedReactions == null ? 'all' : (chat.allowedReactions!.isEmpty ? 'none' : 'some');
  final picked = {...(chat.allowedReactions ?? all)};
  final ok = await showModalBottomSheet<bool>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSt) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Reactions', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [ButtonSegment(value: 'all', label: Text('All')), ButtonSegment(value: 'some', label: Text('Some')), ButtonSegment(value: 'none', label: Text('None'))],
              selected: {mode},
              onSelectionChanged: (s) => setSt(() => mode = s.first),
            ),
            if (mode == 'some') ...[
              const SizedBox(height: 12),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final e in all)
                  FilterChip(
                    label: Text(e, style: const TextStyle(fontSize: 20)),
                    selected: picked.contains(e),
                    onSelected: (v) => setSt(() => v ? picked.add(e) : picked.remove(e)),
                  ),
              ]),
            ],
            const SizedBox(height: 16),
            AuroraButton(label: 'Save', onPressed: () => Navigator.pop(ctx, true)),
          ]),
        ),
      ),
    ),
  );
  if (ok != true || !context.mounted) return;
  try {
    await store.updateChat(chat.id, {'allowed_reactions': mode == 'all' ? null : (mode == 'none' ? <String>[] : picked.toList())});
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// Long text settings (welcome message, rules).
Future<void> editChatText(BuildContext context, Chat chat, {required String field, required String title, required String hint, required int max, required String current}) async {
  final ctl = TextEditingController(text: current);
  final v = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctl, maxLength: max, maxLines: 6, minLines: 3, autofocus: true, decoration: InputDecoration(hintText: hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('Save')),
      ],
    ),
  );
  if (v == null || !context.mounted) return;
  try {
    await context.read<ChatStore>().updateChat(chat.id, {field: v});
    if (context.mounted) showInfo(context, v.isEmpty ? 'Removed' : 'Saved');
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// Channel → discussion group: one of my groups where I'm an admin (or none).
Future<void> pickDiscussionGroup(BuildContext context, Chat channel) async {
  final store = context.read<ChatStore>();
  final groups = store.chats.where((c) => c.isGroup && c.isAdmin).toList();
  final picked = await showModalBottomSheet<int>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
        child: ListView(shrinkWrap: true, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text('Discussion group', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Every new post is also shared in this group so subscribers can talk about it.', style: TextStyle(color: Brand.muted)),
          ),
          if (channel.linkedChat != null)
            ListTile(leading: const Icon(Icons.link_off_rounded, color: Colors.red), title: const Text('Unlink the group'), onTap: () => Navigator.pop(ctx, 0)),
          if (groups.isEmpty)
            const Padding(padding: EdgeInsets.all(20), child: Text('Create a group first (you need to be its admin).')),
          for (final g in groups)
            ListTile(
              leading: Avatar(id: g.id, name: g.title, url: g.avatarAbsolute, size: 40),
              title: Text(g.title),
              subtitle: Text('${g.memberCount} members'),
              trailing: channel.linkedChat?.id == g.id ? const Icon(Icons.check_circle_rounded, color: Brand.accent) : null,
              onTap: () => Navigator.pop(ctx, g.id),
            ),
        ]),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  try {
    await store.updateChat(channel.id, {'linked_chat_id': picked == 0 ? null : picked});
    if (context.mounted) showInfo(context, picked == 0 ? 'Discussion group unlinked' : 'Discussion group linked');
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

const channelCategories = <String, (IconData, String)>{
  'news': (Icons.newspaper_rounded, 'News'),
  'tech': (Icons.memory_rounded, 'Tech'),
  'sports': (Icons.sports_soccer_rounded, 'Sports'),
  'entertainment': (Icons.movie_rounded, 'Entertainment'),
  'education': (Icons.school_rounded, 'Education'),
  'business': (Icons.business_center_rounded, 'Business'),
  'religion': (Icons.mosque_rounded, 'Religion'),
  'lifestyle': (Icons.spa_rounded, 'Lifestyle'),
  'gaming': (Icons.sports_esports_rounded, 'Gaming'),
  'other': (Icons.category_rounded, 'Other'),
};

Future<void> pickChannelCategory(BuildContext context, Chat chat) async {
  final v = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
    context: context,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Align(alignment: Alignment.centerLeft, child: Text('Category in the channel directory', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
          ),
          for (final e in channelCategories.entries)
            ListTile(
              leading: Icon(e.value.$1),
              title: Text(e.value.$2),
              trailing: chat.category == e.key ? const Icon(Icons.check_rounded, color: Brand.accent) : null,
              onTap: () => Navigator.pop(ctx, e.key),
            ),
        ]),
      ),
    ),
  );
  if (v == null || !context.mounted) return;
  try {
    await context.read<ChatStore>().updateChat(chat.id, {'category': v});
  } catch (e) {
    if (context.mounted) showError(context, e);
  }
}

// ------------------------------------------------------------------ channel directory
class ChannelDirectoryScreen extends StatefulWidget {
  const ChannelDirectoryScreen({super.key});

  @override
  State<ChannelDirectoryScreen> createState() => _ChannelDirectoryScreenState();
}

class _ChannelDirectoryScreenState extends State<ChannelDirectoryScreen> {
  String _cat = 'trending';
  final _q = TextEditingController();
  List<Map<String, dynamic>>? _list;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final my = ++_req;
    setState(() => _list = null);
    try {
      final r = await context.read<ChatStore>().channelDirectory(category: _cat, q: _q.text.trim());
      if (!mounted || my != _req) return;
      setState(() => _list = ((r['channels'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList());
    } catch (e) {
      if (mounted && my == _req) {
        setState(() => _list = []);
        showError(context, e);
      }
    }
  }

  Future<void> _open(Map<String, dynamic> c) async {
    final store = context.read<ChatStore>();
    final id = ((c['id'] ?? c['chat_id']) as num).toInt();
    try {
      if (c['is_member'] != true) {
        final joined = await store.joinPublic(id);
        if (joined == null) {
          if (mounted) showInfo(context, 'Join request sent to the admins');
          return;
        }
      }
      final chat = await store.getChat(id);
      if (!mounted) return;
      Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: id, initial: chat)));
      setState(() => c['is_member'] = true);
    } on ApiException catch (e) {
      if (!mounted) return;
      final paid = await subscribeIfNeeded(context, e);
      if (paid != null && mounted) {
        final chat = await store.getChat(paid);
        if (!mounted) return;
        Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: paid, initial: chat)));
        setState(() => c['is_member'] = true);
      } else if (e.code != 'subscription_required' && mounted) {
        showError(context, e);
      }
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final cats = <String, (IconData, String)>{'trending': (Icons.local_fire_department_rounded, 'Trending'), ...channelCategories};
    return Scaffold(
      appBar: AppBar(title: const Text('Explore channels')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            controller: _q,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _load(),
            decoration: InputDecoration(
              hintText: 'Search channels',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: IconButton(icon: const Icon(Icons.arrow_forward_rounded), onPressed: _load),
            ),
          ),
        ),
        SizedBox(
          height: 46,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
            for (final e in cats.entries)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(
                  avatar: Icon(e.value.$1, size: 18, color: _cat == e.key ? Colors.white : Brand.muted),
                  label: Text(e.value.$2),
                  selected: _cat == e.key,
                  onSelected: (_) {
                    setState(() => _cat = e.key);
                    _load();
                  },
                ),
              ),
          ]),
        ),
        Expanded(
          child: list == null
              ? const Center(child: CircularProgressIndicator())
              : list.isEmpty
                  ? const EmptyState(tali: 'think', title: 'No channels here yet', subtitle: 'Public channels pick a category in Channel info → Category.')
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 24),
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final c = list[i];
                        final id = ((c['id'] ?? c['chat_id']) as num).toInt();
                        final member = c['is_member'] == true;
                        final avatar = c['avatar_url'] as String?;
                        return ListTile(
                          onTap: () => _open(c),
                          leading: Avatar(id: id, name: '${c['title']}', url: avatar == null ? null : AppConfig.absolute(avatar), size: 50),
                          title: Row(children: [
                            Flexible(child: Text('${c['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
                            if (c['is_verified'] == true) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.verified_rounded, size: 16, color: Brand.sky)),
                            if (c['promoted'] == true)
                              Container(
                                margin: const EdgeInsets.only(left: 6),
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                decoration: BoxDecoration(color: Brand.violet.withValues(alpha: .14), borderRadius: BorderRadius.circular(6)),
                                child: const Text('Promoted', style: TextStyle(color: Brand.violet, fontSize: 10.5, fontWeight: FontWeight.w800)),
                              ),
                          ]),
                          subtitle: Text(
                            '${c['count_hidden'] == true ? 'Official channel' : '${compactNumber((c['member_count'] as num?)?.toInt() ?? 0)} subscribers'}'
                            '${((c['new_this_week'] as num?)?.toInt() ?? 0) > 0 ? ' · +${c['new_this_week']} this week' : ''}'
                            '${'${c['description'] ?? ''}'.isEmpty ? '' : '\n${c['description']}'}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          isThreeLine: '${c['description'] ?? ''}'.isNotEmpty,
                          trailing: member
                              ? const Icon(Icons.check_circle_rounded, color: Brand.accent)
                              : FilledButton(
                                  style: FilledButton.styleFrom(minimumSize: const Size(64, 36), padding: const EdgeInsets.symmetric(horizontal: 14)),
                                  onPressed: () => _open(c),
                                  child: const Text('Join'),
                                ),
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}

/// Human check for new members, flood & link blocking, blocked words, quiet joins.
class GroupProtectionScreen extends StatefulWidget {
  const GroupProtectionScreen({super.key, required this.chatId});
  final int chatId;

  @override
  State<GroupProtectionScreen> createState() => _GroupProtectionScreenState();
}

class _GroupProtectionScreenState extends State<GroupProtectionScreen> {
  bool _busy = false;

  Future<void> _set(Map<String, dynamic> body) async {
    setState(() => _busy = true);
    try {
      await context.read<ChatStore>().updateChat(widget.chatId, body);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addWords(List<String> current) async {
    final c = TextEditingController();
    final words = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Block words'),
        content: TextField(
          controller: c,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(hintText: 'One or more words, separated by commas'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.split(RegExp(r'[,\n]')).map((w) => w.trim().toLowerCase()).where((w) => w.length >= 2).toList()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (words == null || words.isEmpty) return;
    await _set({'banned_words': {...current, ...words}.toList()});
  }

  Future<void> _pickPenalty(String current) async {
    final picked = await showModalBottomSheet<String>(sheetAnimationStyle: const AnimationStyle(duration: Duration(milliseconds: 200), reverseDuration: Duration(milliseconds: 150)), 
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('Every message Guard stops is a warning. On the 3rd warning in 24 hours:', style: TextStyle(color: Brand.muted)),
          ),
          for (final o in const [
            ('none', Icons.block_rounded, 'Only stop the message'),
            ('mute', Icons.volume_off_rounded, 'Mute for 24 hours'),
            ('remove', Icons.person_remove_rounded, 'Remove from the group'),
          ])
            ListTile(
              leading: Icon(o.$2, color: o.$1 == 'none' ? Brand.muted : Colors.red),
              title: Text(o.$3),
              trailing: o.$1 == current ? const Icon(Icons.check_rounded, color: Brand.primary) : null,
              onTap: () => Navigator.pop(ctx, o.$1),
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (picked != null && picked != current) await _set({'guard_penalty': picked});
  }

  @override
  Widget build(BuildContext context) {
    final chat = context.watch<ChatStore>().chatById(widget.chatId);
    if (chat == null) return const Scaffold();
    final words = chat.bannedWords;
    return Scaffold(
      appBar: AppBar(
        title: const Text('🛡 Group Guard'),
        bottom: _busy ? const PreferredSize(preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2)) : null,
      ),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        SettingsGroup(title: 'New members', children: [
          SettingsSwitchTile(
            icon: Icons.smart_toy_outlined,
            color: const Color(0xFF12A150),
            title: 'Human check',
            subtitle: 'People who join must tap “I’m not a robot” within 5 minutes or they are removed',
            value: chat.joinCaptcha,
            onChanged: (v) => _set({'join_captcha': v}),
          ),
          SettingsSwitchTile(
            icon: Icons.shield_moon_rounded,
            color: Brand.violet,
            title: 'Raid shield',
            subtitle: 'If 10+ people join within a minute, the human check turns on by itself',
            value: chat.raidShield,
            onChanged: (v) => _set({'raid_shield': v}),
          ),
          SettingsSwitchTile(
            icon: Icons.shield_rounded,
            color: Brand.green,
            title: 'Limit new members',
            subtitle: 'No links, photos or files in their first 24 hours',
            value: chat.newMemberLimits,
            onChanged: (v) => _set({'new_member_limits': v}),
          ),
          SettingsSwitchTile(
            icon: Icons.notifications_off_rounded,
            color: const Color(0xFF5E6B8C),
            title: 'Hide join & leave messages',
            subtitle: 'Keep the chat clean in big groups',
            value: chat.hideService,
            onChanged: (v) => _set({'hide_service': v}),
          ),
        ]),
        SettingsGroup(title: 'Privacy of members', children: [
          SettingsSwitchTile(
            icon: Icons.visibility_off_rounded,
            color: const Color(0xFF5E6B8C),
            title: 'Hide members',
            subtitle: 'Only admins see who is in the group — stops spammers collecting your members',
            value: chat.hiddenMembers,
            onChanged: (v) => _set({'hidden_members': v}),
          ),
        ]),
        SettingsGroup(title: 'Spam filter', children: [
          SettingsSwitchTile(
            icon: Icons.speed_rounded,
            color: Brand.amber,
            title: 'Anti-flood',
            subtitle: 'Stops members sending more than 5 messages in 10 seconds, or the same message again and again',
            value: chat.antiFlood,
            onChanged: (v) => _set({'anti_flood': v}),
          ),
          SettingsSwitchTile(
            icon: Icons.link_off_rounded,
            color: const Color(0xFFE5484D),
            title: 'Block links',
            subtitle: 'Only admins can send links',
            value: chat.antiLinks,
            onChanged: (v) => _set({'anti_links': v}),
          ),
          SettingsSwitchTile(
            icon: Icons.forward_rounded,
            color: const Color(0xFF3E7BFA),
            title: 'Block forwarded messages',
            subtitle: 'Stops ads forwarded from other channels and groups',
            value: chat.antiForward,
            onChanged: (v) => _set({'anti_forward': v}),
          ),
          SettingsSwitchTile(
            icon: Icons.alternate_email_rounded,
            color: const Color(0xFFE5873D),
            title: 'Block mention spam',
            subtitle: 'No more than 5 @mentions in one message',
            value: chat.antiMentions,
            onChanged: (v) => _set({'anti_mentions': v}),
          ),
        ]),
        SettingsGroup(title: '3 strikes', children: [
          SettingsTile(
            icon: Icons.gavel_rounded,
            color: Colors.red,
            title: 'After 3 warnings in 24 hours',
            subtitle: const {'mute': 'Mute the member for 24 hours', 'remove': 'Remove the member from the group'}[chat.guardPenalty] ??
                'Only stop the message (no penalty)',
            onTap: () => _pickPenalty(chat.guardPenalty),
          ),
        ]),
        SettingsGroup(title: 'Blocked words', children: [
          SettingsTile(
            icon: Icons.add_rounded,
            color: Brand.primary,
            title: 'Add words',
            subtitle: 'Messages with these words aren’t sent (admins aren’t affected)',
            onTap: () => _addWords(words),
          ),
          if (words.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final w in words)
                  InputChip(
                    label: Text(w),
                    onDeleted: () => _set({'banned_words': words.where((x) => x != w).toList()}),
                  ),
              ]),
            ),
        ]),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 20),
          child: Text('Admins and the owner are never limited. Everything here is also logged in Recent actions.',
              style: TextStyle(color: Brand.muted, fontSize: 12.5)),
        ),
      ]),
    );
  }
}

/// What ordinary members may send.
class MemberPermissionsScreen extends StatelessWidget {
  const MemberPermissionsScreen({super.key, required this.chatId});
  final int chatId;

  static const _rows = [
    ('media', Icons.photo_library_rounded, 'Photos, videos & files', Brand.sky),
    ('voice', Icons.mic_rounded, 'Voice & video messages', Brand.rose),
    ('stickers', Icons.emoji_emotions_rounded, 'Stickers & GIFs', Brand.amber),
    ('polls', Icons.poll_rounded, 'Polls', Brand.violet),
    ('links', Icons.link_rounded, 'Links', Color(0xFF3C83DE)),
  ];

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ChatStore>();
    final chat = store.chatById(chatId);
    if (chat == null) return const Scaffold();
    final perms = chat.memberPerms;
    return Scaffold(
      appBar: AppBar(title: const Text('Member permissions')),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        SettingsGroup(title: 'What members can send', children: [
          for (final r in _rows)
            SettingsSwitchTile(
              icon: r.$2,
              color: r.$4,
              title: r.$3,
              value: perms[r.$1] ?? true,
              onChanged: (v) async {
                try {
                  await store.updateChat(chatId, {'member_perms': {...perms, r.$1: v}});
                } catch (e) {
                  if (context.mounted) showError(context, e);
                }
              },
            ),
        ]),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 20),
          child: Text('Text messages are always allowed. Admins can send everything.', style: TextStyle(color: Brand.muted, fontSize: 12.5)),
        ),
      ]),
    );
  }
}


/// People removed from a group/channel: they can't rejoin by link until an admin unbans them.
class BannedMembersScreen extends StatefulWidget {
  const BannedMembersScreen({super.key, required this.chat});
  final Chat chat;

  @override
  State<BannedMembersScreen> createState() => _BannedMembersScreenState();
}

class _BannedMembersScreenState extends State<BannedMembersScreen> {
  List<Map<String, dynamic>>? _list;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await context.read<ChatStore>().api.get('/chats/${widget.chat.id}/banned') as List;
      if (mounted) setState(() => _list = r.map((e) => Map<String, dynamic>.from(e as Map)).toList());
    } catch (e) {
      if (mounted) {
        setState(() => _list = []);
        showError(context, e);
      }
    }
  }

  Future<void> _unban(AppUser u) async {
    if (!await confirm(context, 'Unban ${u.name}?', 'They can join again with a link. They are not added back.', ok: 'Unban')) return;
    if (!mounted) return;
    try {
      await context.read<ChatStore>().api.delete('/chats/${widget.chat.id}/banned/${u.id}');
      if (!mounted) return;
      setState(() => _list!.removeWhere((e) => (e['user'] as Map)['id'] == u.id));
      showInfo(context, '${u.name} can join again');
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return Scaffold(
      appBar: AppBar(title: const Text('Removed people')),
      body: list == null
          ? const Center(child: CircularProgressIndicator())
          : list.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text('Nobody is removed.\nPeople you remove appear here and can’t rejoin until you unban them.', textAlign: TextAlign.center, style: TextStyle(color: Brand.muted)),
                  ),
                )
              : ListView(children: [
                  for (final e in list)
                    Builder(builder: (_) {
                      final u = AppUser.fromJson(Map<String, dynamic>.from(e['user'] as Map));
                      final by = e['by'] is Map ? AppUser.fromJson(Map<String, dynamic>.from(e['by'] as Map)).name : (e['reason'] == 'guard' ? '🛡 Group Guard' : e['reason'] == 'admin_panel' ? 'Hushavia team' : null);
                      final when = DateTime.tryParse('${e['created_at']}')?.toLocal();
                      return ListTile(
                        leading: Avatar(id: u.id, name: u.name, url: u.avatarAbsolute, size: 42),
                        title: Text(u.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text([if (by != null) 'Removed by $by', if (when != null) DateFormat('d MMM, HH:mm').format(when)].join(' · ')),
                        trailing: TextButton(onPressed: () => _unban(u), child: const Text('Unban')),
                      );
                    }),
                ]),
    );
  }
}

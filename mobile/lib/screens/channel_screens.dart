import 'global_search_screen.dart' show SimilarChannels;
import 'dart:io';

import '../core/api_client.dart';
import '../widgets/coin_cards.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../models/models.dart';
import '../state/chat_store.dart';
import '../utils/format.dart';
import '../widgets/avatar.dart';
import 'chat_screen.dart';
import '../theme/brand.dart';

// ------------------------------------------------------------------ create poll / quiz
/// Returns the poll JSON ({question, options, anonymous, multiple, quiz, correct_option, explanation}).
class CreatePollScreen extends StatefulWidget {
  const CreatePollScreen({super.key});

  @override
  State<CreatePollScreen> createState() => _CreatePollScreenState();
}

class _CreatePollScreenState extends State<CreatePollScreen> {
  final _question = TextEditingController();
  final _explanation = TextEditingController();
  final List<TextEditingController> _options = [TextEditingController(), TextEditingController()];

  @override
  void dispose() {
    _question.dispose();
    _explanation.dispose();
    for (final c in _options) {
      c.dispose();
    }
    super.dispose();
  }
  bool _anonymous = true;
  bool _multiple = false;
  bool _quiz = false;
  int? _correct;
  int? _closeIn; // seconds; null = stays open until closed by hand

  static const _durations = [
    (null, 'No limit'),
    (3600, '1 hour'),
    (6 * 3600, '6 hours'),
    (86400, '1 day'),
    (3 * 86400, '3 days'),
    (7 * 86400, '1 week'),
  ];

  void _done() {
    final q = _question.text.trim();
    final opts = _options.map((c) => c.text.trim()).where((t) => t.isNotEmpty).toList();
    if (q.isEmpty) return showInfo(context, 'Write a question');
    if (opts.length < 2) return showInfo(context, 'Add at least 2 options');
    if (opts.toSet().length != opts.length) return showInfo(context, 'Options must be different');
    if (_quiz && (_correct == null || _correct! >= opts.length || _options[_correct!].text.trim().isEmpty)) {
      return showInfo(context, 'Tap the circle next to the correct answer');
    }
    // map the correct index to the filtered (non-empty) list
    int? correct;
    if (_quiz) {
      final text = _options[_correct!].text.trim();
      correct = opts.indexOf(text);
    }
    Navigator.pop(context, {
      'question': q,
      'options': opts,
      'anonymous': _anonymous,
      'multiple': _quiz ? false : _multiple,
      'quiz': _quiz,
      if (_quiz) 'correct_option': correct,
      if (_quiz && _explanation.text.trim().isNotEmpty) 'explanation': _explanation.text.trim(),
      if (_closeIn != null) 'close_in_sec': _closeIn,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_quiz ? 'New quiz' : 'New poll'),
        actions: [TextButton(onPressed: _done, child: const Text('Create'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _question,
            maxLength: 300,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Question'),
          ),
          const SizedBox(height: 8),
          Text(_quiz ? 'Options — tap the circle to mark the correct answer' : 'Options', style: const TextStyle(fontWeight: FontWeight.w600)),
          for (var i = 0; i < _options.length; i++)
            Row(children: [
              if (_quiz)
                IconButton(
                  icon: Icon(_correct == i ? Icons.check_circle : Icons.radio_button_unchecked, color: _correct == i ? Brand.accent : null),
                  onPressed: () => setState(() => _correct = i),
                ),
              Expanded(
                child: TextField(
                  controller: _options[i],
                  maxLength: 100,
                  decoration: InputDecoration(hintText: 'Option ${i + 1}', counterText: ''),
                ),
              ),
              if (_options.length > 2)
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: () => setState(() {
                    _options.removeAt(i);
                    if (_correct != null && _correct! >= _options.length) _correct = null;
                  }),
                ),
            ]),
          if (_options.length < 10)
            TextButton.icon(
              onPressed: () => setState(() => _options.add(TextEditingController())),
              icon: const Icon(Icons.add),
              label: const Text('Add option'),
            ),
          const Divider(),
          SwitchListTile(title: const Text('Anonymous voting'), value: _anonymous, onChanged: (v) => setState(() => _anonymous = v)),
          SwitchListTile(
            title: const Text('Multiple answers'),
            value: _multiple && !_quiz,
            onChanged: _quiz ? null : (v) => setState(() => _multiple = v),
          ),
          SwitchListTile(
            title: const Text('Quiz mode'),
            subtitle: const Text('One correct answer, shown after voting'),
            value: _quiz,
            onChanged: (v) => setState(() => _quiz = v),
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Close automatically'),
            subtitle: const Text('Voting stops and everyone sees the final result'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(spacing: 8, runSpacing: 4, children: [
              for (final (secs, label) in _durations)
                ChoiceChip(label: Text(label), selected: _closeIn == secs, onSelected: (_) => setState(() => _closeIn = secs)),
            ]),
          ),
          if (_quiz)
            TextField(
              controller: _explanation,
              maxLength: 200,
              decoration: const InputDecoration(labelText: 'Explanation (optional)', hintText: 'Shown after answering'),
            ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ scheduled messages
Future<DateTime?> pickScheduleTime(BuildContext context, {DateTime? initial}) async {
  final now = DateTime.now();
  final suggested = initial != null && initial.isAfter(now)
      ? initial
      : now.add(const Duration(minutes: 10));
  final day = await showDatePicker(
    context: context,
    firstDate: now,
    lastDate: now.add(const Duration(days: 365)),
    initialDate: suggested,
  );
  if (day == null || !context.mounted) return null;
  final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(suggested));
  if (time == null || !context.mounted) return null;
  final result = DateTime(day.year, day.month, day.day, time.hour, time.minute);
  if (!result.isAfter(DateTime.now().add(const Duration(seconds: 30)))) {
    showInfo(context, 'Pick a time in the future');
    return null;
  }
  return result;
}

Future<String?> editPostText(BuildContext context, {
  required String title, required String text, required String action,
  int maxLength = 4096, bool requiredText = false,
}) async {
  var value = text;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Text(title),
        content: TextFormField(
          initialValue: text,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          maxLength: maxLength,
          onChanged: (v) => update(() => value = v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: requiredText && value.trim().isEmpty ? null : () => Navigator.pop(ctx, value.trim()),
            child: Text(action),
          ),
        ],
      ),
    ),
  );
}

int postTextLimit(Object? type) => switch (type) {
  'poll' => 300,
  'text' => 4096,
  _ => 1024,
};

class ScheduledScreen extends StatefulWidget {
  const ScheduledScreen({super.key, required this.chatId, this.channel = false});
  final int chatId;
  final bool channel;

  @override
  State<ScheduledScreen> createState() => _ScheduledScreenState();
}

class _ScheduledScreenState extends State<ScheduledScreen> {
  List<Map<String, dynamic>>? _items;
  bool _loadFailed = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await context.read<ChatStore>().listScheduled(widget.chatId);
      if (mounted) setState(() { _items = rows; _loadFailed = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadFailed = true);
      showError(context, e);
    }
  }

  Future<void> _act(String action, Map<String, dynamic> row) async {
    if (_busy) return;
    final id = (row['id'] as num).toInt();
    final revision = (row['revision'] as num?)?.toInt();
    final store = context.read<ChatStore>();
    setState(() => _busy = true);
    try {
      if (action == 'cancel') {
        if (!await confirm(context, 'Cancel schedule?', 'This message will be removed from the schedule.', ok: 'Cancel schedule', danger: true)) return;
        await store.cancelScheduled(id, chatId: revision == null ? null : widget.chatId);
      } else if (revision != null) {
        String? text;
        DateTime? at;
        if (action == 'edit') {
          final type = row['type'];
          text = await editPostText(context, title: 'Edit scheduled message', text: '${row['text'] ?? ''}',
            action: 'Save', maxLength: postTextLimit(type), requiredText: type == 'text' || type == 'poll');
          if (text == null) return;
        } else if (action == 'reschedule' || action == 'retry_at') {
          at = await pickScheduleTime(context, initial: DateTime.tryParse('${row['send_at']}')?.toLocal());
          if (at == null) return;
        } else if (!await confirm(context, 'Retry delivery?', 'The message will be queued to send now.', ok: 'Retry')) {
          return;
        }
        if (!mounted) return;
        await store.updateScheduled(widget.chatId, id, revision, text: text, at: at, retry: action == 'retry' || action == 'retry_at');
      }
      if (mounted) await _load();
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
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.channel ? 'Scheduled posts' : 'Scheduled messages'),
        actions: [IconButton(tooltip: 'Refresh schedule', onPressed: _busy ? null : _load, icon: const Icon(Icons.refresh))],
      ),
      body: items == null
          ? Center(child: _loadFailed
              ? TextButton(onPressed: _load, child: const Text('Retry loading schedule'))
              : const CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  if (items.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('Nothing scheduled.\nType a message and hold the send button to schedule it.', textAlign: TextAlign.center),
                    ),
                  for (final row in items) _row(row),
                ],
              ),
            ),
    );
  }

  Widget _row(Map<String, dynamic> row) {
    final at = DateTime.parse(row['send_at'] as String).toLocal();
    final failed = row['status'] == 'failed';
    final author = row['author'] is Map ? AppUser.fromJson(Map<String, dynamic>.from(row['author'] as Map)).name : null;
    final text = '${row['text'] ?? ''}';
    return ListTile(
      leading: Icon(failed ? Icons.error_outline : Icons.schedule, color: failed ? Brand.rose : null),
      title: Text(text.isEmpty ? '${row['type'] ?? 'Message'} attachment' : text, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text([
        if (author != null) author,
        if (failed) 'Failed: ${row['error'] ?? 'Delivery failed'}'
        else if (row['error'] != null) '${row['error']}'
        else if (at.isBefore(DateTime.now())) 'Waiting to send'
        else 'Sends ${chatListTime(at)} at ${messageTime(at)}',
      ].join('\n')),
      trailing: row['can_manage'] == false ? null : PopupMenuButton<String>(
        enabled: !_busy,
        tooltip: 'Scheduled message actions',
        onSelected: (action) => _act(action, row),
        itemBuilder: (_) => [
          if (row['can_edit_text'] == true) const PopupMenuItem(value: 'edit', child: Text('Edit text')),
          if (row['revision'] != null && !failed) const PopupMenuItem(value: 'reschedule', child: Text('Reschedule')),
          if (failed && row['revision'] != null) ...[
            const PopupMenuItem(value: 'retry', child: Text('Retry now')),
            const PopupMenuItem(value: 'retry_at', child: Text('Retry at another time')),
          ],
          const PopupMenuItem(value: 'cancel', child: Text('Cancel schedule')),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ statistics
class ChatStatsScreen extends StatefulWidget {
  const ChatStatsScreen({super.key, required this.chat});
  final Chat chat;

  @override
  State<ChatStatsScreen> createState() => _ChatStatsScreenState();
}

class _ChatStatsScreenState extends State<ChatStatsScreen> {
  Map<String, dynamic>? _s;

  @override
  void initState() {
    super.initState();
    context.read<ChatStore>().stats(widget.chat.id).then((s) {
      if (mounted) setState(() => _s = s);
    }).catchError((e) {
      if (mounted) showError(context, e);
    });
  }

  /// One bar per source: invite links by their name, the public link, approved requests, added by admins.
  List<Widget> _sources(List<Map> list) {
    final total = list.fold<int>(0, (a, r) => a + ((r['count'] as num?)?.toInt() ?? 0));
    IconData icon(String k) => switch (k) { 'invite' => Icons.link_rounded, 'approved' => Icons.how_to_reg_rounded, 'added' => Icons.person_add_alt_1_rounded, _ => Icons.public_rounded };
    return [
      for (final r in list)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(children: [
            Icon(icon('${r['kind']}'), size: 18, color: Brand.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('${r['label']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                  Text('${r['count']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                ]),
                const SizedBox(height: 4),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: total == 0 ? 0 : ((r['count'] as num?)?.toDouble() ?? 0) / total,
                    minHeight: 6,
                    backgroundColor: Brand.primary.withValues(alpha: 0.12),
                    color: Brand.primary,
                  ),
                ),
              ]),
            ),
          ]),
        ),
    ];
  }

  Widget _tile(String label, dynamic value, IconData icon, Color color) => Expanded(
        child: Container(
          margin: const EdgeInsets.all(4),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.6)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(height: 8),
            Text(compactNumber((value as num?)?.toInt() ?? int.tryParse('$value') ?? 0), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
            Text(label, style: TextStyle(color: Brand.muted, fontSize: 12)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = _s;
    final members = widget.chat.isChannel ? 'Subscribers' : 'Members';
    int n(dynamic v) => (v as num?)?.toInt() ?? int.tryParse('$v') ?? 0;
    return Scaffold(
      appBar: AppBar(title: const Text('Statistics')),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Row(children: [
                  _tile(members, s['members'], Icons.people_alt_rounded, Brand.violet),
                  _tile('Net change · 7 days', n(s['joined_7d']) - n(s['left_7d']), Icons.trending_up_rounded, n(s['joined_7d']) >= n(s['left_7d']) ? Brand.green : Colors.red),
                ]),
                Row(children: [
                  _tile('Joined · 7 days', s['joined_7d'], Icons.login_rounded, Brand.green),
                  _tile('Left · 7 days', s['left_7d'], Icons.logout_rounded, Colors.red),
                ]),
                Row(children: [
                  _tile('Posts · 30 days', s['posts_30d'], Icons.article_rounded, Brand.sky),
                  _tile('Avg. views / post', s['avg_views_30d'], Icons.visibility_rounded, Brand.primary),
                ]),
                Row(children: [
                  _tile('Reactions · 30 days', s['reactions_30d'], Icons.favorite_rounded, Brand.rose),
                  _tile('Shares · 30 days', s['shares_30d'], Icons.shortcut_rounded, Brand.amber),
                ]),
                const SizedBox(height: 16),
                Text('New ${members.toLowerCase()} — last 30 days', style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                SizedBox(height: 120, child: _Bars(points: (s['joins_30d'] as List).map((p) => n((p as Map)['count'])).toList())),
                if ((s['sources_30d'] as List?)?.isNotEmpty ?? false) ...[
                  const SizedBox(height: 20),
                  Text('Where new ${members.toLowerCase()} came from · 30 days', style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  ..._sources(List<Map>.from(s['sources_30d'] as List)),
                ],
                const SizedBox(height: 20),
                const Text('Top posts · 30 days', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                ...(s['top_posts'] as List).map((p) {
                  final m = Map<String, dynamic>.from(p as Map);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: BorderRadius.circular(14)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${m['text'] ?? ''}'.isNotEmpty ? stripFormatting('${m['text']}') : '[${m['type']}]', maxLines: 2, overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 6),
                      Row(children: [
                        Icon(Icons.visibility_rounded, size: 15, color: Brand.muted),
                        Text(' ${compactNumber(n(m['views']))}   ', style: TextStyle(color: Brand.muted, fontSize: 12)),
                        Icon(Icons.favorite_rounded, size: 15, color: Brand.muted),
                        Text(' ${compactNumber(n(m['reactions']))}   ', style: TextStyle(color: Brand.muted, fontSize: 12)),
                        Icon(Icons.shortcut_rounded, size: 15, color: Brand.muted),
                        Text(' ${compactNumber(n(m['shares']))}', style: TextStyle(color: Brand.muted, fontSize: 12)),
                      ]),
                    ]),
                  );
                }),
              ],
            ),
    );
  }
}

class _Bars extends StatelessWidget {
  const _Bars({required this.points});
  final List<int> points;

  @override
  Widget build(BuildContext context) {
    final maxV = points.fold<int>(1, (m, v) => v > m ? v : m);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: points
          .map((v) => Expanded(
                child: Tooltip(
                  message: '$v',
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    height: v == 0 ? 2 : 110 * v / maxV,
                    decoration: BoxDecoration(
                      gradient: v == 0 ? null : Brand.aurora,
                      color: v == 0 ? Colors.black12 : null,
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                    ),
                  ),
                ),
              ))
          .toList(),
    );
  }
}

// ------------------------------------------------------------------ new channel
class NewChannelScreen extends StatefulWidget {
  const NewChannelScreen({super.key});

  @override
  State<NewChannelScreen> createState() => _NewChannelScreenState();
}

class _NewChannelScreenState extends State<NewChannelScreen> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _username = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _username.dispose();
    super.dispose();
  }
  bool _public = false;
  String? _avatar;
  bool _busy = false;

  Future<void> _create() async {
    if (_title.text.trim().isEmpty) {
      showInfo(context, 'Enter a channel name');
      return;
    }
    if (_public && _username.text.trim().length < 5) {
      showInfo(context, 'Public channels need a link of at least 5 characters');
      return;
    }
    setState(() => _busy = true);
    try {
      final chat = await context.read<ChatStore>().createChannel(
            title: _title.text.trim(),
            description: _desc.text.trim(),
            username: _public ? _username.text.trim().replaceFirst('@', '') : null,
            avatarPath: _avatar,
          );
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New channel')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(children: [
            GestureDetector(
              onTap: () async {
                final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1024, imageQuality: 85);
                if (x != null && mounted) setState(() => _avatar = x.path);
              },
              child: CircleAvatar(
                radius: 32,
                backgroundColor: Brand.primary,
                backgroundImage: _avatar != null ? FileImage(File(_avatar!)) : null,
                child: _avatar == null ? const Icon(Icons.add_a_photo, color: Colors.white) : null,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: TextField(
                controller: _title,
                autofocus: true,
                maxLength: 128,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Channel name'),
              ),
            ),
          ]),
          TextField(controller: _desc, maxLength: 255, maxLines: 3, decoration: const InputDecoration(labelText: 'Description (optional)')),
          const SizedBox(height: 8),
          Text('Only admins can post in a channel. Subscribers read, react and vote in polls.', style: TextStyle(color: Brand.muted)),
          RadioListTile<bool>(
            value: false,
            groupValue: _public,
            title: const Text('Private channel'),
            subtitle: const Text('People join with an invite link'),
            onChanged: (v) => setState(() => _public = v!),
          ),
          RadioListTile<bool>(
            value: true,
            groupValue: _public,
            title: const Text('Public channel'),
            subtitle: const Text('Anyone can find it in search and join'),
            onChanged: (v) => setState(() => _public = v!),
          ),
          if (_public)
            TextField(
              controller: _username,
              maxLength: 32,
              decoration: const InputDecoration(labelText: 'Public link', prefixText: '@', helperText: '5–32 letters, digits or _'),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _busy ? null : _create,
        child: _busy ? const CircularProgressIndicator(color: Colors.white) : const Icon(Icons.check),
      ),
    );
  }
}

// ------------------------------------------------------------------ public group / channel preview
class PublicChatPreviewScreen extends StatefulWidget {
  const PublicChatPreviewScreen({super.key, required this.info});
  final Map<String, dynamic> info;

  @override
  State<PublicChatPreviewScreen> createState() => _PublicChatPreviewScreenState();
}

class _PublicChatPreviewScreenState extends State<PublicChatPreviewScreen> {
  bool _busy = false;

  Future<void> _join() async {
    final store = context.read<ChatStore>();
    final id = (widget.info['chat_id'] as num).toInt();
    setState(() => _busy = true);
    try {
      final chat = widget.info['is_member'] == true ? await store.getChat(id) : await store.joinPublic(id);
      if (!mounted) return;
      if (chat == null) {
        showInfo(context, 'Request sent — the admins will review it');
        Navigator.pop(context);
        return;
      }
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
    } on ApiException catch (e) {
      if (!mounted) return;
      final paid = await subscribeIfNeeded(context, e);
      if (paid != null && mounted) {
        final chat = await store.getChat(paid);
        if (mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ChatScreen(chatId: chat.id, initial: chat)));
      } else if (e.code != 'subscription_required' && mounted) {
        showError(context, e);
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.info;
    final isChannel = i['type'] == 'channel';
    final avatar = i['avatar_url'] as String?;
    return Scaffold(
      appBar: AppBar(),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Center(
            child: Avatar(
              id: (i['chat_id'] as num).toInt(),
              name: '${i['title']}',
              url: avatar == null ? null : AppConfig.absolute(avatar),
              size: 96,
            ),
          ),
          const SizedBox(height: 12),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Flexible(child: Text('${i['title']}', style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center)),
            if (i['is_verified'] == true) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.verified, color: Brand.primary)),
          ]),
          Text(
            '${i['username'] != null ? '@${i['username']} · ' : ''}${i['count_hidden'] == true ? 'Official channel' : '${i['member_count']} ${isChannel ? 'subscribers' : 'members'}'}',
            textAlign: TextAlign.center,
            style: TextStyle(color: Brand.muted),
          ),
          if ('${i['description'] ?? ''}'.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('${i['description']}', textAlign: TextAlign.center),
          ],
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _busy ? null : _join,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            child: Text(i['is_member'] == true
                ? 'Open'
                : (isChannel ? (((i['sub_price'] as num?) ?? 0) > 0 ? 'Join · ${i['sub_price']} coins / 30 days' : 'Join channel') : (i['join_approval'] == true ? 'Request to join' : 'Join group'))),
          ),
          if (isChannel) ...[const SizedBox(height: 12), SimilarChannels(chatId: (i['chat_id'] as num).toInt())],
        ],
      ),
    );
  }
}

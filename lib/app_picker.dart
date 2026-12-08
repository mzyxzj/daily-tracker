// 选 App：从手机上装的应用里挑一个，存包名 + 名字。
//
// 之前这里是一个「App 包名（可选）」的输入框，要求人自己填 com.xxx.yyy——
// 实际上没人背得下包名，填进去的是「蓝色星原：旅谣」，点开必然失败。
// 现在直接列出来搜：输「星原」两个字就够。
//
// 列表靠原生的 listApps（manifest 里声明了 MAIN/LAUNCHER 的 <queries>）。
// 万一某个 ROM 一个都列不出来，右上角还能回到手填包名。

import 'package:flutter/material.dart';

import 'app_update.dart';

const Color _kBg = Color(0xFF0B0F17);
const Color _kInk = Color(0xFFF8FAFC);
const Color _kSub = Color(0xFF94A3B8);
const Color _kBlue = Color(0xFF7DD3FC);
const Color _kGreen = Color(0xFF4ADE80);

class AppPickerPage extends StatefulWidget {
  final String currentPackage;
  const AppPickerPage({super.key, this.currentPackage = ''});

  @override
  State<AppPickerPage> createState() => _AppPickerPageState();
}

class _AppPickerPageState extends State<AppPickerPage> {
  final TextEditingController _q = TextEditingController();
  List<InstalledApp> _all = const [];
  bool _loading = true;
  String _kw = '';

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
    final list = await AppNative.listApps();
    if (!mounted) return;
    setState(() {
      _all = list;
      _loading = false;
    });
  }

  bool _looksLikePackage(String s) =>
      s.contains('.') && !s.contains(' ') && !RegExp(r'[^\x00-\x7F]').hasMatch(s);

  Future<void> _manual() async {
    final c = TextEditingController(text: widget.currentPackage);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF151B26),
        title: const Text('直接填包名', style: TextStyle(fontSize: 15, color: _kInk)),
        content: TextField(
          controller: c,
          autofocus: true,
          style: const TextStyle(fontSize: 13, color: _kInk),
          decoration: const InputDecoration(
            hintText: 'com.phoenix.read',
            hintStyle: TextStyle(fontSize: 12.5, color: Colors.white24),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('算了', style: TextStyle(fontSize: 13, color: _kSub)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
            child: const Text('就它', style: TextStyle(fontSize: 13, color: _kBlue)),
          ),
        ],
      ),
    );
    c.dispose();
    if (v == null || v.isEmpty || !mounted) return;
    final hit = _all.where((a) => a.package == v).toList();
    Navigator.of(context).pop(hit.isEmpty ? InstalledApp(v, v) : hit.first);
  }

  @override
  Widget build(BuildContext context) {
    final kw = _kw.trim().toLowerCase();
    final hits = kw.isEmpty
        ? _all
        : _all
            .where((a) =>
                a.name.toLowerCase().contains(kw) ||
                a.package.toLowerCase().contains(kw))
            .toList();
    final asPkg = kw.isEmpty ? null : _q.text.trim();

    return Scaffold(
      backgroundColor: _kBg,
      appBar: AppBar(
        backgroundColor: _kBg,
        elevation: 0,
        title: const Text('选一个 App',
            style: TextStyle(fontSize: 15, color: _kInk)),
        actions: [
          TextButton(
            onPressed: _manual,
            child: const Text('填包名', style: TextStyle(fontSize: 13, color: _kSub)),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: TextField(
              controller: _q,
              autofocus: true,
              style: const TextStyle(fontSize: 14, color: _kInk),
              onChanged: (v) => setState(() => _kw = v),
              decoration: InputDecoration(
                isDense: true,
                hintText: '输名字，比如「星原」「B站」',
                hintStyle: const TextStyle(fontSize: 13, color: Colors.white24),
                prefixIcon: const Icon(Icons.search, size: 18, color: _kSub),
                suffixIcon: _kw.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 16, color: _kSub),
                        onPressed: () {
                          _q.clear();
                          setState(() => _kw = '');
                        },
                      ),
                filled: true,
                fillColor: const Color(0xFF151B26),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.only(top: 40),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: _kSub),
              ),
            )
          else
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 24),
                itemCount: hits.length + (asPkg != null && _looksLikePackage(asPkg) ? 1 : 0),
                separatorBuilder: (_, __) => const Divider(
                    height: 1, thickness: 0.5, color: Color(0xFF1B2230)),
                itemBuilder: (ctx, i) {
                  // 第一行：直接把输入的包名当答案（用户从别处抄来的）
                  if (asPkg != null &&
                      _looksLikePackage(asPkg) &&
                      i == 0) {
                    return ListTile(
                      dense: true,
                      leading: const Icon(Icons.terminal, size: 18, color: _kSub),
                      title: Text('用这个包名：$asPkg',
                          style: const TextStyle(fontSize: 13, color: _kBlue)),
                      onTap: () => Navigator.of(context)
                          .pop(InstalledApp(asPkg, asPkg)),
                    );
                  }
                  final a = hits[i - (asPkg != null && _looksLikePackage(asPkg) ? 1 : 0)];
                  final on = a.package == widget.currentPackage;
                  return ListTile(
                    dense: true,
                    title: Text(a.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13.5,
                            color: on ? _kGreen : _kInk)),
                    subtitle: Text(a.package,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10.5, color: _kSub)),
                    trailing: on
                        ? const Icon(Icons.check, size: 16, color: _kGreen)
                        : null,
                    onTap: () => Navigator.of(context).pop(a),
                  );
                },
              ),
            ),
          if (!_loading && _all.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: Text(
                '一个应用都没读出来。可能是系统限制了「读取已安装应用」——\n'
                '点右上角「填包名」也能用，包名在应用详情页最下面能看到。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, height: 1.7, color: _kSub),
              ),
            ),
        ]),
      ),
    );
  }
}

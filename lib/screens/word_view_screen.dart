import 'package:audioplayers/audioplayers.dart';
import 'package:chewie/chewie.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_windows/webview_windows.dart'
    if (dart.library.js_interop) '../stubs/webview_windows_stub.dart'
    if (dart.library.js) '../stubs/webview_windows_stub.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../models/word.dart';
import '../services/database_service.dart';
import '../services/progress_service.dart';
import '../services/translation_service.dart';
import '../services/word_api_service.dart';
import '../widgets/cached_media_image.dart';
import '../widgets/highlight_text.dart';

class WordViewScreen extends StatefulWidget {
  final int wordId;
  final String? wordText;
  final Widget? bottomNavigationBarOverride;

  const WordViewScreen({
    super.key,
    required this.wordId,
    this.wordText,
    this.bottomNavigationBarOverride,
  });

  @override
  State<WordViewScreen> createState() => _WordViewScreenState();
}

class _WordViewScreenState extends State<WordViewScreen> {
  WordData? _wordData;
  WordProgress? _progress;
  bool _isKnown = false;
  bool _isQueued = false;
  bool _isLoading = true;
  String _error = '';
  String? _translatedWord;
  String? _playingAudioKey;
  Map<String, int> _learningWords = {};

  final AudioPlayer _audioPlayer = AudioPlayer();

  // Optional YouTube video playback state
  WordVideo? _playingVideo;
  WebviewController? _webviewController;
  VideoPlayerController? _videoPlayerController;
  ChewieController? _chewieController;
  String? _videoError;

  @override
  void initState() {
    super.initState();
    _refreshStatus();
    _learningWords = _getLearningWords();

    _audioPlayer.onPlayerStateChanged.listen((state) {
      if ((state == PlayerState.completed || state == PlayerState.stopped) &&
          mounted) {
        setState(() => _playingAudioKey = null);
      }
    });

    _loadData();
    _fetchTranslation();
  }

  @override
  void dispose() {
    _audioPlayer.dispose();
    _disposeVideoControllers();
    super.dispose();
  }

  void _disposeVideoControllers() {
    _webviewController?.dispose();
    _webviewController = null;
    _chewieController?.dispose();
    _chewieController = null;
    _videoPlayerController?.dispose();
    _videoPlayerController = null;
  }

  void _refreshStatus() {
    final p = ProgressService();
    _progress = p.getProgress(widget.wordId);
    _isKnown = p.knownWordIds.contains(widget.wordId);
    _isQueued = p.isInLearningQueue(widget.wordId);
  }

  Map<String, int> _getLearningWords() {
    final progress = ProgressService();
    final Map<String, int> words = {};
    for (final wp in progress.learningWords) {
      final w = DatabaseService.getWordById(wp.wordId);
      if (w != null) words[w.text.toLowerCase()] = w.id;
    }
    for (final id in progress.queuedWordsToLearn) {
      final w = DatabaseService.getWordById(id);
      if (w != null) words[w.text.toLowerCase()] = w.id;
    }
    return words;
  }

  void _fetchTranslation() {
    final wordText =
        widget.wordText ?? DatabaseService.getWordById(widget.wordId)?.text;
    if (wordText == null || wordText.trim().isEmpty) return;
    TranslationService().translate(wordText).then((trans) {
      if (mounted && trans != null && trans.isNotEmpty) {
        setState(() => _translatedWord = trans);
      }
    });
  }

  Future<void> _loadData() async {
    try {
      final raw = await WordApiService.fetchWordData(
        widget.wordId.toString(),
        wordText: widget.wordText,
      );
      if (!mounted) return;
      if (raw.isEmpty) {
        setState(() {
          _error = 'Données introuvables pour ce mot.';
          _isLoading = false;
        });
      } else {
        setState(() {
          _wordData = WordData.fromJson(widget.wordId, raw);
          _isLoading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Erreur lors du chargement : $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _playWordAudio({required bool isQuebec}) async {
    final dictWord = DatabaseService.getWordById(widget.wordId);
    final wordText = _wordData?.word.isNotEmpty == true
        ? _wordData!.word
        : (widget.wordText ?? dictWord?.text ?? '');
    if (wordText.isEmpty) return;

    final key = isQuebec ? 'qc' : 'fr';
    setState(() => _playingAudioKey = key);
    try {
      final path = await WordApiService.getAudioPath(
        widget.wordId.toString(),
        wordText: wordText,
        isQuebec: isQuebec,
      );
      if (path.isNotEmpty) {
        await _audioPlayer.play(
          path.startsWith('data:') ? UrlSource(path) : DeviceFileSource(path),
        );
      }
    } catch (_) {
      if (mounted) setState(() => _playingAudioKey = null);
    }
  }

  Future<void> _playSentenceTts(String text, String key) async {
    setState(() => _playingAudioKey = key);
    try {
      final path = await WordApiService.getSentenceAudioPath(text);
      if (path.isNotEmpty) {
        await _audioPlayer.play(
          path.startsWith('data:') ? UrlSource(path) : DeviceFileSource(path),
        );
      }
    } catch (_) {
      if (mounted) setState(() => _playingAudioKey = null);
    }
  }

  Future<void> _playTatoebaAudio(AudioSentence item) async {
    final key = 'tat_${item.id}';
    setState(() => _playingAudioKey = key);
    try {
      final path = await WordApiService.getNativeSentenceAudioPath(
        widget.wordId,
        item.audioUrl,
      );
      if (path != null && path.isNotEmpty) {
        await _audioPlayer.play(DeviceFileSource(path));
      } else {
        await _audioPlayer.play(UrlSource(item.audioUrl));
      }
    } catch (_) {
      if (mounted) setState(() => _playingAudioKey = null);
    }
  }

  Future<void> _playVideo(WordVideo video) async {
    _disposeVideoControllers();
    setState(() {
      _playingVideo = video;
      _videoError = null;
    });

    try {
      final yt = YoutubeExplode();
      final manifest =
          await yt.videos.streamsClient.getManifest(video.youtubeId);
      final muxed = manifest.muxed.withHighestBitrate();
      yt.close();

      if (defaultTargetPlatform == TargetPlatform.windows) {
        final ctrl = WebviewController();
        await ctrl.initialize();
        final startSec = video.startTimeMs / 1000.0;
        await ctrl.loadStringContent('''
          <html><body style="margin:0;background:#000;">
          <video id="v" src="${muxed.url}" controls autoplay style="width:100%;height:100%;"></video>
          <script>const v=document.getElementById('v');v.onloadedmetadata=()=>{v.currentTime=$startSec;v.play();};</script>
          </body></html>
        ''');
        if (mounted) setState(() => _webviewController = ctrl);
      } else {
        final vp = VideoPlayerController.networkUrl(muxed.url);
        await vp.initialize();
        await vp.seekTo(Duration(milliseconds: video.startTimeMs));
        final chewie = ChewieController(
          videoPlayerController: vp,
          autoPlay: true,
        );
        if (mounted) {
          setState(() {
            _videoPlayerController = vp;
            _chewieController = chewie;
          });
        }
      }
    } catch (e) {
      if (mounted) setState(() => _videoError = 'Vidéo indisponible : $e');
    }
  }

  void _onWordTap(int id, String text) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WordViewScreen(wordId: id, wordText: text),
      ),
    ).then((_) {
      if (mounted) {
        setState(() {
          _refreshStatus();
          _learningWords = _getLearningWords();
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dictWord = DatabaseService.getWordById(widget.wordId);
    final titleText = _wordData?.word.isNotEmpty == true
        ? _wordData!.word
        : (widget.wordText ?? dictWord?.text ?? '');
    final badge = _wordData?.badge.isNotEmpty == true
        ? _wordData!.badge
        : (dictWord?.badge ?? '');
    final ipa = _wordData?.ipa.isNotEmpty == true
        ? _wordData!.ipa
        : (dictWord?.ipa ?? '');
    final rank = DatabaseService.getWordRank(widget.wordId);

    return Scaffold(
      appBar: AppBar(
        title: Text(titleText),
        actions: [
          if (rank != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(right: 16),
                child: Text(
                  '#$rank',
                  style: const TextStyle(color: Colors.white54),
                ),
              ),
            ),
        ],
      ),
      bottomNavigationBar: widget.bottomNavigationBarOverride ??
          _buildDefaultBottomBar(theme),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [theme.scaffoldBackgroundColor, const Color(0xFF1E1B4B)],
          ),
        ),
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _error.isNotEmpty
                ? Center(child: Text(_error))
                : Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: ListView(
                        padding: const EdgeInsets.all(20),
                        children: [
                          _buildHeaderCard(titleText, badge, ipa),
                          if (_playingVideo != null) _buildVideoPlayer(),
                          if (_wordData!.senses.isNotEmpty)
                            _buildSensesSection(titleText),
                          if (_wordData!.audioSentences.isNotEmpty)
                            _buildTatoebaSection(titleText),
                          if (_wordData!.quotes.isNotEmpty)
                            _buildQuotesSection(titleText),
                          if (_wordData!.phrases.isNotEmpty)
                            _buildPhrasesSection(),
                          if (_wordData!.misspellings.isNotEmpty)
                            _buildHomophonesSection(),
                          if (_wordData!.videos.isNotEmpty)
                            _buildVideosSection(),
                        ],
                      ),
                    ),
                  ),
      ),
    );
  }

  Widget _buildHeaderCard(String word, String badge, String ipa) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            word,
                            style: const TextStyle(
                              fontSize: 32,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          if (badge.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF6366F1)
                                    .withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                badge,
                                style: const TextStyle(
                                  color: Colors.lightBlueAccent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (ipa.isNotEmpty)
                            Text(
                              '/$ipa/',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 16,
                              ),
                            ),
                          if (_translatedWord != null)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.amber.withValues(alpha: 0.18),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                _translatedWord!,
                                style: const TextStyle(
                                  color: Colors.amberAccent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => _playWordAudio(isQuebec: false),
                            icon: Icon(
                              _playingAudioKey == 'fr'
                                  ? Icons.graphic_eq
                                  : Icons.volume_up_rounded,
                              size: 18,
                            ),
                            label: const Text('France (FR)'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _playWordAudio(isQuebec: true),
                            icon: Icon(
                              _playingAudioKey == 'qc'
                                  ? Icons.graphic_eq
                                  : Icons.volume_up_rounded,
                              size: 18,
                            ),
                            label: const Text('Québec (CA)'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (_wordData?.imageUrl != null &&
                    _wordData!.imageUrl!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: CachedMediaImage(
                        wordId: widget.wordId,
                        imageUrl: _wordData!.imageUrl!,
                        width: 110,
                        height: 110,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSensesSection(String selfWord) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Définitions & Exemples',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        ..._wordData!.senses.asMap().entries.map((entry) {
          final idx = entry.key;
          final s = entry.value;
          return Card(
            margin: const EdgeInsets.only(bottom: 12),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (s.ty.isNotEmpty)
                    Text(
                      '${idx + 1}. ${s.ty}',
                      style: const TextStyle(
                        color: Colors.indigoAccent,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                  const SizedBox(height: 6),
                  HighlightText(
                    text: s.de,
                    selfWord: selfWord,
                    learningWords: _learningWords,
                    normalStyle: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      height: 1.4,
                    ),
                    onWordTap: _onWordTap,
                  ),
                  if (s.ex.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          icon: Icon(
                            _playingAudioKey == 'ex_$idx'
                                ? Icons.graphic_eq
                                : Icons.play_circle_outline,
                            size: 20,
                            color: Colors.cyanAccent,
                          ),
                          onPressed: () => _playSentenceTts(s.ex, 'ex_$idx'),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: HighlightText(
                            text: '« ${s.ex} »',
                            selfWord: selfWord,
                            learningWords: _learningWords,
                            normalStyle: const TextStyle(
                              color: Colors.white70,
                              fontStyle: FontStyle.italic,
                              fontSize: 14,
                              height: 1.35,
                            ),
                            onWordTap: _onWordTap,
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (s.sy.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Synonymes : ${s.sy}',
                      style: const TextStyle(
                        color: Colors.greenAccent,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  if (s.op.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Antonymes : ${s.op}',
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildTatoebaSection(String selfWord) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Phrases parlées (Voix natives)',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        ..._wordData!.audioSentences.map((item) {
          final active = _playingAudioKey == 'tat_${item.id}';
          return Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: IconButton(
                icon: Icon(
                  active ? Icons.graphic_eq : Icons.play_circle_fill_rounded,
                  color: Colors.cyanAccent,
                  size: 30,
                ),
                onPressed: () => _playTatoebaAudio(item),
              ),
              title: HighlightText(
                text: item.text,
                selfWord: selfWord,
                learningWords: _learningWords,
                normalStyle: const TextStyle(color: Colors.white, fontSize: 15),
                onWordTap: _onWordTap,
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildQuotesSection(String selfWord) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Citations littéraires',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        ..._wordData!.quotes.map((q) {
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (q.imageUrl != null && q.imageUrl!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: ClipOval(
                        child: CachedMediaImage(
                          wordId: widget.wordId,
                          imageUrl: q.imageUrl!,
                          width: 48,
                          height: 48,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => const Icon(Icons.person),
                        ),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        HighlightText(
                          text: '« ${q.text} »',
                          selfWord: selfWord,
                          learningWords: _learningWords,
                          normalStyle: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            height: 1.4,
                          ),
                          onWordTap: _onWordTap,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '— ${q.authorName}${q.authorRole.isNotEmpty ? ' (${q.authorRole})' : ''}',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildPhrasesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Expressions & Locutions',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _wordData!.phrases
                  .map(
                    (p) => ActionChip(
                      avatar: const Icon(Icons.volume_up, size: 16),
                      label: Text(p.doText),
                      onPressed: () =>
                          _playSentenceTts(p.doText, 'phr_${p.doText}'),
                    ),
                  )
                  .toList(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHomophonesSection() {
    final items = _wordData!.misspellings
        .split(RegExp(r'[,|]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (items.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Homophones & Pièges',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: items.map((h) => Chip(label: Text(h))).toList(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildVideosSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Extraits vidéo',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        ..._wordData!.videos.map(
          (v) => Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: const Icon(Icons.play_circle_filled, color: Colors.redAccent),
              title: Text(v.title),
              subtitle: Text(
                v.subtitles,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _playVideo(v),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildVideoPlayer() {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: SizedBox(
        height: 240,
        child: _videoError != null
            ? Center(child: Text(_videoError!))
            : defaultTargetPlatform == TargetPlatform.windows
                ? (_webviewController != null
                    ? Webview(_webviewController!)
                    : const Center(child: CircularProgressIndicator()))
                : (_chewieController != null
                    ? Chewie(controller: _chewieController!)
                    : const Center(child: CircularProgressIndicator())),
      ),
    );
  }

  Widget _buildDefaultBottomBar(ThemeData theme) {
    return SafeArea(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border(
            top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _isQueued
                    ? null
                    : () async {
                        await ProgressService().markAsToLearn(widget.wordId);
                        if (mounted) setState(() => _refreshStatus());
                      },
                icon: Icon(
                  _isQueued ? Icons.hourglass_top : Icons.add_circle_outline,
                ),
                label: Text(
                  _isKnown
                      ? 'Réapprendre'
                      : (_progress != null
                          ? 'Étape SRS ${_progress!.rememberCount}/11'
                          : (_isQueued ? 'Dans la file' : 'À apprendre')),
                ),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _isKnown
                  ? null
                  : () async {
                      await ProgressService().markAsKnown(widget.wordId);
                      if (mounted) setState(() => _refreshStatus());
                    },
              icon: const Icon(Icons.check_circle_outline),
              label: Text(_isKnown ? 'Maîtrisé' : 'Connu'),
            ),
          ],
        ),
      ),
    );
  }
}

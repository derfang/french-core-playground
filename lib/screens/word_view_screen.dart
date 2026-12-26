import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:audioplayers/audioplayers.dart';
import '../services/word_api_service.dart';
import '../services/progress_service.dart';
import '../services/database_service.dart';
import '../services/settings_service.dart';
import '../services/media_cache_service.dart';
import '../services/translation_service.dart';
import '../services/encryption_service.dart';
import '../services/firebase_service.dart';
import '../services/review_question_service.dart';
import 'login_screen.dart';
import '../l10n/app_strings.dart';
import '../models/word.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import 'package:url_launcher/url_launcher.dart';
import '../widgets/highlight_text.dart';
import '../widgets/cached_media_image.dart';
import 'package:video_player/video_player.dart';
import 'package:chewie/chewie.dart' hide VideoQuality;
// Use real webview_windows on Windows; fall back to a no-op stub on all other platforms
import 'package:webview_windows/webview_windows.dart'
    if (dart.library.js_interop) '../stubs/webview_windows_stub.dart'
    if (dart.library.js) '../stubs/webview_windows_stub.dart';

enum WordCardLayout { list, grid, slide }

class WordViewScreen extends StatefulWidget {
  final int wordId;
  final String? wordText;
  final Widget? bottomNavigationBarOverride;
  const WordViewScreen({
    Key? key,
    required this.wordId,
    this.wordText,
    this.bottomNavigationBarOverride,
  }) : super(key: key);

  @override
  _WordViewScreenState createState() => _WordViewScreenState();
}

class _WordViewScreenState extends State<WordViewScreen>
    with SingleTickerProviderStateMixin {
  WordData? _wordData;
  WordProgress? _progress;
  bool _isKnown = false;
  bool _isQueued = false;
  final AudioPlayer _audioPlayer = AudioPlayer();
  late AnimationController _shimmerController;

  WordVideo? _playingVideo;
  // Windows video controller
  WebviewController? _webviewController;
  // Android / non-Windows video controllers
  VideoPlayerController? _videoPlayerController;
  ChewieController? _chewieController;
  String? _videoError;
  int _currentVideoPositionMs = 0;

  bool _isLoading = true;
  bool _isCloudFallback = false;
  String _error = '';
  static WordCardLayout get _defaultCardLayout {
    final saved = SettingsService().wordCardLayout;
    if (saved != null) {
      for (final val in WordCardLayout.values) {
        if (val.name == saved) return val;
      }
    }
    return defaultTargetPlatform == TargetPlatform.android
        ? WordCardLayout.slide
        : WordCardLayout.grid;
  }

  static WordCardLayout _cardLayout = _defaultCardLayout;
  static bool _isShuffledContent = true;
  int _shuffleSeedOffset = 0;
  bool _lastIsQuebec = SettingsService().preferQuebecAccent;
  String? _currentlyPlayingTextId;
  bool _isSentenceLoading = false;
  Map<String, int> _learningWords = {};
  String? _translatedWord;
  List<GlobalKey> _senseCardKeys = [];
  int? _highlightedSenseIndex;
  final GlobalKey _definitionsSectionKey = GlobalKey();
  final GlobalKey<_SlidingCardsViewState> _sensesSlideKey =
      GlobalKey<_SlidingCardsViewState>();

  void _ensureSenseCardKeys(int count) {
    if (_senseCardKeys.length != count) {
      _senseCardKeys = List.generate(count, (_) => GlobalKey());
    }
  }

  void _jumpToSense(int senseIndex) {
    final data = _wordData;
    if (data == null || senseIndex < 0 || senseIndex >= data.senses.length) {
      return;
    }
    setState(() => _highlightedSenseIndex = senseIndex);
    Future.delayed(const Duration(milliseconds: 1800), () {
      if (mounted && _highlightedSenseIndex == senseIndex) {
        setState(() => _highlightedSenseIndex = null);
      }
    });

    if (_cardLayout == WordCardLayout.slide) {
      final secCtx = _definitionsSectionKey.currentContext;
      if (secCtx != null) {
        Scrollable.ensureVisible(
          secCtx,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
          alignment: 0.08,
        );
      }
      _sensesSlideKey.currentState?.jumpToPage(senseIndex);
    } else {
      _ensureSenseCardKeys(data.senses.length);
      final targetCtx = _senseCardKeys[senseIndex].currentContext;
      if (targetCtx != null) {
        Scrollable.ensureVisible(
          targetCtx,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
          alignment: 0.12,
        );
      }
    }
  }

  Future<void> _showAttachToMeaningSheet(String imageUrl, WordData data) async {
    if (data.senses.isEmpty) return;
    final senseOverrides =
        ProgressService().getSenseImageOverridesForWord(widget.wordId);
    final currentLinkedIdx = data.senseIndexForImage(
      imageUrl,
      senseOverrides: senseOverrides,
    );
    final cleanUrl = imageUrl.trim();
    String? manualOverrideSenseId;
    for (final s in data.senses) {
      if (ProgressService().getPreferredSenseImage(widget.wordId, s.id)?.trim() ==
          cleanUrl) {
        manualOverrideSenseId = s.id;
        break;
      }
    }

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF14182B),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.link_rounded,
                      color: Colors.cyanAccent,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AppStrings.t(
                          'Attach picture to meaning',
                          'Associer l\'image à un sens',
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (manualOverrideSenseId != null)
                      TextButton(
                        onPressed: () async {
                          await ProgressService().setPreferredSenseImage(
                            widget.wordId,
                            manualOverrideSenseId!,
                            null,
                          );
                          if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                          if (mounted) setState(() {});
                        },
                        child: Text(
                          AppStrings.t('Reset', 'Réinitialiser'),
                          style: const TextStyle(color: Colors.amberAccent),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: data.senses.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final sense = data.senses[idx];
                      final isLinked = currentLinkedIdx == idx;
                      return Material(
                        color: isLinked
                            ? Colors.cyan.withOpacity(0.16)
                            : Colors.white.withOpacity(0.04),
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () async {
                            await ProgressService().setPreferredSenseImage(
                              widget.wordId,
                              sense.id,
                              imageUrl,
                            );
                            if (sheetCtx.mounted) Navigator.pop(sheetCtx);
                            if (mounted) setState(() {});
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.cyanAccent.withOpacity(0.18),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    '#${idx + 1}',
                                    style: const TextStyle(
                                      color: Colors.cyanAccent,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    sense.de,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ),
                                if (isLinked)
                                  const Icon(
                                    Icons.check_circle_rounded,
                                    color: Colors.cyanAccent,
                                    size: 20,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _setCardLayout(WordCardLayout layout) {
    setState(() => _cardLayout = layout);
    SettingsService().setWordCardLayout(layout.name);
  }

  @override
  void initState() {
    super.initState();
    final savedLayout = SettingsService().wordCardLayout;
    if (savedLayout != null) {
      for (final val in WordCardLayout.values) {
        if (val.name == savedLayout) {
          _cardLayout = val;
          break;
        }
      }
    }

    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    // Initialize progress and status immediately from local state
    _progress = ProgressService().getProgress(widget.wordId);
    _isKnown = ProgressService().knownWordIds.contains(widget.wordId);
    _isQueued = ProgressService().isInLearningQueue(widget.wordId);

    _audioPlayer.onPlayerStateChanged.listen((state) {
      if (state == PlayerState.completed || state == PlayerState.stopped) {
        if (mounted) {
          setState(() {
            _currentlyPlayingTextId = null;
            _isSentenceLoading = false;
          });
        }
      }
    });
    _loadData();
    _fetchTranslation();
    _learningWords = _getLearningWords();
  }

  void _fetchTranslation() {
    final targetLang = SettingsService().translationLanguage;
    if (targetLang == 'off' || targetLang.trim().isEmpty) return;
    // Prefer curated Gemini Helium English meaning over Google Translate for EN
    if (targetLang == 'en' &&
        _wordData != null &&
        _wordData!.englishMeaning.trim().isNotEmpty) {
      if (mounted) {
        setState(() {
          _translatedWord = _wordData!.englishMeaning.trim();
        });
      }
      return;
    }
    final wordText =
        widget.wordText ?? DatabaseService.getWordById(widget.wordId)?.text;
    if (wordText == null || wordText.trim().isEmpty) return;
    TranslationService().translate(wordText).then((trans) {
      if (!mounted) return;
      // Do not overwrite curated EnglishMeaning if WordData finished loading first
      if (targetLang == 'en' &&
          _wordData != null &&
          _wordData!.englishMeaning.trim().isNotEmpty) {
        return;
      }
      if (trans != null && trans.isNotEmpty) {
        setState(() {
          _translatedWord = trans;
        });
      }
    });
  }

  Map<String, int> _getLearningWords() {
    final progress = ProgressService();
    Map<String, int> words = {};
    for (var wp in progress.learningWords) {
      final w = DatabaseService.getWordById(wp.wordId);
      if (w != null) words[w.text.toLowerCase()] = w.id;
    }
    for (var id in progress.queuedWordsToLearn) {
      final w = DatabaseService.getWordById(id);
      if (w != null) words[w.text.toLowerCase()] = w.id;
    }
    return words;
  }

  void _onWordTap(int id, String text) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => WordViewScreen(wordId: id, wordText: text),
      ),
    );
  }

  @override
  void dispose() {
    _shimmerController.dispose();
    _webviewController?.dispose();
    _chewieController?.dispose();
    _videoPlayerController?.dispose();
    _audioPlayer.dispose();
    super.dispose();
  }

  Map<String, dynamic>? _pendingZannData;

  Future<void> _loadData() async {
    try {
      final json = await WordApiService.fetchWordData(
        widget.wordId.toString(),
        wordText: widget.wordText,
        onBackgroundUpdate: (freshJson) {
          if (!mounted) return;
          final freshData = WordData.fromJson(widget.wordId, freshJson);
          if (freshData.senses.isEmpty) return;
          MediaCacheService.cacheWordMedia(widget.wordId, freshData);
          final targetLang = SettingsService().translationLanguage;
          setState(() {
            _wordData = freshData;
            _isCloudFallback = false;
            if (targetLang == 'en' &&
                freshData.englishMeaning.trim().isNotEmpty) {
              _translatedWord = freshData.englishMeaning.trim();
            }
          });
        },
      );

      final data = WordData.fromJson(widget.wordId, json);

      if (data.senses.isEmpty) {
        final dictWord = DatabaseService.getWordById(widget.wordId);
        if (dictWord != null) {
          final fallback = ReviewQuestionService.buildFallbackWordData(dictWord);
          if (mounted) {
            setState(() {
              _wordData = fallback;
              _isCloudFallback = true;
              _isLoading = false;
              _error = '';
            });
          }
          return;
        }
        if (mounted) {
          setState(() {
            _isLoading = false;
          });
          _showRetrySnackBar();
        }
        return;
      }

      if (_pendingZannData != null) {
        _wordData = data;
        _mergeZannData(_pendingZannData!);
        _pendingZannData = null;
      }
      MediaCacheService.cacheWordMedia(widget.wordId, data);

      if (mounted) {
        final targetLang = SettingsService().translationLanguage;
        setState(() {
          _wordData = data;
          _isCloudFallback = false;
          if (targetLang == 'en' && data.englishMeaning.trim().isNotEmpty) {
            _translatedWord = data.englishMeaning.trim();
          }
          _progress = ProgressService().getProgress(widget.wordId);
          _isKnown = ProgressService().knownWordIds.contains(widget.wordId);
          _isQueued = ProgressService().isInLearningQueue(widget.wordId);
          _isLoading = false;
          _error = '';
        });

        // Autoplay the audio when the word loads
        _playAudio(isQuebec: SettingsService().preferQuebecAccent, useGoogleTts: false);
      }
    } catch (e) {
      final dictWord = DatabaseService.getWordById(widget.wordId);
      if (dictWord != null && mounted) {
        final fallback = ReviewQuestionService.buildFallbackWordData(dictWord);
        setState(() {
          _wordData = fallback;
          _isCloudFallback = true;
          _isLoading = false;
          _error = '';
        });
        return;
      }
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
        _showRetrySnackBar();
      }
    }
  }

  void _showRetrySnackBar() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              color: Colors.amberAccent,
              size: 20,
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Could not load word details. Check network.',
                style: TextStyle(color: Colors.white, fontSize: 13),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF1E293B),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Colors.white12),
        ),
        action: SnackBarAction(
          label: AppStrings.t('Retry', 'Réessayer'),
          textColor: Colors.cyanAccent,
          onPressed: () {
            setState(() {
              _isLoading = true;
              _error = '';
            });
            _loadData();
            _fetchTranslation();
          },
        ),
      ),
    );
  }

  void _mergeZannData(Map<String, dynamic> extraData) {
    if (_wordData == null) return;

    // 1. Merge Quotes
    if (extraData['ZannQuotes'] is List) {
      final zannQuotes = extraData['ZannQuotes'] as List;
      for (final zq in zannQuotes) {
        if (zq is! Map) continue;
        final zqMap = Map<String, dynamic>.from(zq);
        final text = zqMap['Text']?.toString() ?? '';
        final imageSrc = zqMap['ImageSrc']?.toString() ?? '';
        if (imageSrc.isNotEmpty) {
          for (final q in _wordData!.quotes) {
            if (text.contains(q.text) ||
                q.text.contains(text) ||
                q.authorName == zqMap['Name']?.toString()) {
              q.imageUrl = imageSrc;
              break;
            }
          }
        }
      }
    }

    // 2. Merge Senses & Tips Images
    final rawZannSenses = extraData['ZannSenses'];
    final List<Map<String, dynamic>> zannSenses = [];
    if (rawZannSenses is List) {
      for (final item in rawZannSenses) {
        if (item is Map) {
          zannSenses.add(Map<String, dynamic>.from(item));
        }
      }
    }
    String? mainImageUrl = extraData['ZannWordImage']?.toString();

    if (zannSenses.isNotEmpty) {
      if (mainImageUrl == null || mainImageUrl.isEmpty) {
        mainImageUrl = zannSenses.first['ImageSrc']?.toString();
      }
      if (_wordData!.imageUrl == null || _wordData!.imageUrl!.isEmpty) {
        _wordData!.imageUrl = mainImageUrl;
      }

      for (final sense in _wordData!.senses) {
        final zSenseList =
            zannSenses.where((s) => s['id']?.toString() == sense.id).toList();
        if (zSenseList.isNotEmpty) {
          final zSense = zSenseList.first;
          final img = zSense['ImageSrc']?.toString();
          if (img != null && img.isNotEmpty) {
            sense.imageUrl = img;
          }

          final zTips = zSense['Tips'];
          if (zTips is List) {
            for (int i = 0; i < sense.tips.length && i < zTips.length; i++) {
              final tipItem = zTips[i];
              if (tipItem is Map) {
                final tipImg = tipItem['imageUrl']?.toString();
                if (tipImg != null && tipImg.isNotEmpty) {
                  sense.tips[i].imageUrl = tipImg;
                }
              }
            }
          }
        }
      }

      // Cache newly retrieved images to disk in background
      MediaCacheService.cacheWordMedia(widget.wordId, _wordData!);
    }
  }

  Future<void> _playSentence(String text, String id) async {
    if (_currentlyPlayingTextId == id && !_isSentenceLoading) {
      await _audioPlayer.stop();
      setState(() {
        _currentlyPlayingTextId = null;
      });
      return;
    }
    await _audioPlayer.stop();
    setState(() {
      _currentlyPlayingTextId = id;
      _isSentenceLoading = true;
    });
    try {
      final path = await WordApiService.getSentenceAudioPath(text, isQuebec: _lastIsQuebec);
      if (path.startsWith('http') || path.startsWith('data:')) {
        await _audioPlayer.play(UrlSource(path));
      } else {
        await _audioPlayer.play(DeviceFileSource(path));
      }
      if (mounted) {
        setState(() {
          _isSentenceLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _currentlyPlayingTextId = null;
          _isSentenceLoading = false;
        });
      }
    }
  }

  Widget _buildInlineAudioButton(String text, String id) {
    if (_currentlyPlayingTextId == id) {
      if (_isSentenceLoading) {
        return const Padding(
          padding: EdgeInsets.all(12.0),
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        );
      } else {
        return IconButton(
          icon: const Icon(Icons.stop_circle_outlined, color: Colors.redAccent),
          onPressed: () => _playSentence(text, id),
        );
      }
    }
    return IconButton(
      icon: Icon(
        Icons.volume_up_outlined,
        color: Theme.of(context).colorScheme.primary,
      ),
      onPressed: () => _playSentence(text, id),
    );
  }

  MuxedStreamInfo _selectOptimizedMuxedStream(StreamManifest manifest) {
    final muxed = manifest.muxed.toList();
    if (muxed.isEmpty) throw Exception('No muxed streams available');

    // Prefer 480p for fast startup and low data usage
    final p480 = muxed.where((s) => s.videoQuality == VideoQuality.medium480);
    if (p480.isNotEmpty) return p480.first;

    // Fallback to 360p
    final p360 = muxed.where((s) => s.videoQuality == VideoQuality.medium360);
    if (p360.isNotEmpty) return p360.first;

    // Lowest available muxed stream to preserve bandwidth
    muxed.sort((a, b) => a.bitrate.compareTo(b.bitrate));
    return muxed.first;
  }

  Future<void> _playVideo(WordVideo video) async {
    _closeVideo();
    setState(() {
      _playingVideo = video;
      _currentVideoPositionMs = video.startTimeMs;
      _videoPlayerController = null;
      _chewieController = null;
      _videoError = null;
    });

    if (Theme.of(context).platform == TargetPlatform.windows) {
      // ── Windows path: use webview_windows ──────────────────────────────
      final controller = WebviewController();
      await controller.initialize();

      try {
        final yt = YoutubeExplode();
        final manifest = await yt.videos.streamsClient.getManifest(
          video.youtubeId,
        );
        final streamInfo = _selectOptimizedMuxedStream(manifest);
        final rawUrl = streamInfo.url.toString();
        yt.close();

        final html =
            '''
          <!DOCTYPE html>
          <html>
            <body style="margin:0;padding:0;background-color:black;display:flex;justify-content:center;align-items:center;height:100vh;overflow:hidden;">
              <video width="100%" height="100%" controls autoplay style="outline:none;">
                <source src="$rawUrl" type="video/mp4">
              </video>
              <script>
                var video = document.querySelector('video');
                video.currentTime = ${video.startTimeMs / 1000};
                video.play();
                video.addEventListener('timeupdate', function() {
                  window.chrome.webview.postMessage(JSON.stringify({type: 'timeupdate', currentTime: video.currentTime * 1000}));
                });
              </script>
            </body>
          </html>
        ''';
        await controller.loadStringContent(html);
        controller.webMessage.listen((msg) {
          try {
            final data = jsonDecode(msg);
            if (data['type'] == 'timeupdate' &&
                mounted &&
                _playingVideo == video) {
              final pos = (data['currentTime'] as num).toInt();
              if ((pos - _currentVideoPositionMs).abs() > 200) {
                setState(() {
                  _currentVideoPositionMs = pos;
                });
              }
            }
          } catch (_) {}
        });
      } catch (e) {
        print('YoutubeExplode Error (Windows): $e');
        controller.loadingState.listen((state) async {
          if (state == LoadingState.navigationCompleted) {
            await controller.executeScript('''
              try {
                document.cookie = "CONSENT=YES+cb.20230101-08-p0.en+FX+0; path=/; domain=.youtube.com";
                setInterval(function() {
                  document.body.style.setProperty('overflow', 'hidden', 'important');
                  document.body.style.setProperty('background-color', 'black', 'important');
                  var player = document.querySelector('#ytd-player') || document.querySelector('#player-container') || document.querySelector('#player');
                  if (player) {
                    player.style.setProperty('position', 'fixed', 'important');
                    player.style.setProperty('top', '0', 'important');
                    player.style.setProperty('left', '0', 'important');
                    player.style.setProperty('width', '100vw', 'important');
                    player.style.setProperty('height', '100vh', 'important');
                    player.style.setProperty('z-index', '999999', 'important');
                    player.style.setProperty('background-color', 'black', 'important');
                  }
                  var video = document.querySelector('video');
                  if (video) { video.style.setProperty('object-fit', 'contain', 'important'); }
                }, 100);
              } catch(err) {}
            ''');
          }
        });
        await controller.loadUrl(
          'https://www.youtube.com/watch?v=${video.youtubeId}&t=${video.startTimeMs ~/ 1000}s',
        );
      }

      if (mounted) setState(() => _webviewController = controller);
    } else {
      // ── Android / other platforms: use video_player + chewie ───────────
      try {
        final yt = YoutubeExplode();
        final manifest = await yt.videos.streamsClient.getManifest(
          video.youtubeId,
        );
        final streamInfo = _selectOptimizedMuxedStream(manifest);
        final rawUrl = streamInfo.url.toString();
        yt.close();

        final vpController = VideoPlayerController.networkUrl(
          Uri.parse(rawUrl),
          httpHeaders: {'User-Agent': 'Mozilla/5.0'},
        );
        await vpController.initialize();
        await vpController.seekTo(Duration(milliseconds: video.startTimeMs));

        vpController.addListener(() {
          if (mounted && _playingVideo == video) {
            final pos = vpController.value.position.inMilliseconds;
            if ((pos - _currentVideoPositionMs).abs() > 200) {
              setState(() {
                _currentVideoPositionMs = pos;
              });
            }
          }
        });

        final chewieController = ChewieController(
          videoPlayerController: vpController,
          autoPlay: true,
          looping: false,
          aspectRatio: 16 / 9,
          allowFullScreen: true,
          materialProgressColors: ChewieProgressColors(
            playedColor: const Color(0xFF6366F1),
            handleColor: const Color(0xFF6366F1),
            backgroundColor: Colors.grey,
            bufferedColor: Colors.grey.shade400,
          ),
        );

        if (mounted) {
          setState(() {
            _videoPlayerController = vpController;
            _chewieController = chewieController;
          });
        }
      } catch (e) {
        print('Error loading video on Android: $e');
        if (mounted) {
          setState(() {
            _playingVideo = video;
            _videoError = AppStrings.t(
              'Could not load video in-app. Open in YouTube instead.',
              'Impossible de lire la vidéo ici. Ouvrez-la sur YouTube.',
            );
          });
        }
      }
    }
  }

  void _closeVideo() {
    _webviewController?.dispose();
    _chewieController?.dispose();
    _videoPlayerController?.dispose();
    setState(() {
      _playingVideo = null;
      _currentVideoPositionMs = 0;
      _webviewController = null;
      _videoPlayerController = null;
      _chewieController = null;
      _videoError = null;
    });
  }

  Widget _buildVideoSubtitles(WordVideo video, ThemeData theme) {
    final bool isPlaying = _playingVideo == video;
    final int relativeMs = isPlaying
        ? (_currentVideoPositionMs - video.startTimeMs)
        : -1;

    // If segments exist, build paragraph with active sentence pill and vocabulary highlights
    if (video.segments.isNotEmpty) {
      int activeIndex = -1;
      if (isPlaying && relativeMs >= 0) {
        for (int i = 0; i < video.segments.length; i++) {
          final seg = video.segments[i];
          if (relativeMs >= seg.startMs && relativeMs <= seg.endMs) {
            activeIndex = i;
            break;
          }
        }
      }

      final List<InlineSpan> paragraphSpans = [];

      for (int i = 0; i < video.segments.length; i++) {
        final seg = video.segments[i];
        final bool isActive = (i == activeIndex);

        final baseStyle = TextStyle(
          color: isActive ? Colors.white : Colors.white.withOpacity(0.85),
          fontSize: 16,
          height: 1.6,
          letterSpacing: 0.2,
          backgroundColor: isActive
              ? const Color(0x406366F1)
              : Colors.transparent,
        );

        final segSpans = HighlightText.buildSpans(
          text: seg.text,
          selfWord: widget.wordText?.toLowerCase() ?? '',
          learningWords: _learningWords,
          normalStyle: baseStyle,
          onWordTap: _onWordTap,
        );

        if (i > 0) {
          paragraphSpans.add(const TextSpan(text: ' '));
        }

        paragraphSpans.addAll(segSpans);
      }

      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.4),
          border: Border(
            top: BorderSide(color: Colors.white.withOpacity(0.05)),
          ),
        ),
        child: RichText(
          textAlign: TextAlign.center,
          text: TextSpan(children: paragraphSpans),
        ),
      );
    }

    // Fallback if no timing segments were parsed: highlight vocabulary on full subtitle string
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.4),
        border: Border(top: BorderSide(color: Colors.white.withOpacity(0.05))),
      ),
      child: HighlightText(
        text: video.subtitles,
        selfWord: widget.wordText?.toLowerCase() ?? '',
        learningWords: _learningWords,
        onWordTap: _onWordTap,
        textAlign: TextAlign.center,
        normalStyle: const TextStyle(
          color: Colors.white,
          fontSize: 16,
          height: 1.5,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _buildAudioBtn(String flag, IconData icon, VoidCallback onTap, {String? tooltip}) {
    final btn = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.05),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.white12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(flag, style: const TextStyle(fontSize: 14)),
            const SizedBox(width: 6),
            Icon(icon, size: 18, color: Colors.white70),
          ],
        ),
      ),
    );

    if (tooltip != null) {
      return Tooltip(message: tooltip, child: btn);
    }
    return btn;
  }

  Future<void> _playAudio({
    required bool isQuebec,
    required bool useGoogleTts,
  }) async {
    setState(() {
      _lastIsQuebec = isQuebec;
      if (_currentlyPlayingTextId != null) {
        _audioPlayer.stop();
        _currentlyPlayingTextId = null;
      }
    });
    try {
      final path = await WordApiService.getAudioPath(
        widget.wordId.toString(),
        wordText: widget.wordText ?? _wordData?.word,
        isQuebec: isQuebec,
        useGoogleTts: useGoogleTts,
      );
      if (path.startsWith('http') || path.startsWith('data:')) {
        await _audioPlayer.play(UrlSource(path));
      } else {
        await _audioPlayer.play(DeviceFileSource(path));
      }
    } catch (e) {
      if (!useGoogleTts) {
        print('Edge Neural TTS failed, falling back to Google TTS...');
        await _playAudio(isQuebec: isQuebec, useGoogleTts: true);
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppStrings.t('Failed to play audio: ${e.toString()}', 'Échec de lecture audio : ${e.toString()}'))),
        );
      }
    }
  }

  Widget _buildAppBarTitle() {
    final dictWord = DatabaseService.getWordById(widget.wordId);
    final wordText =
        (widget.wordText ?? dictWord?.text ?? 'WORD').toUpperCase();
    final rank = DatabaseService.getWordRank(widget.wordId);
    final badge = _wordData?.badge.isNotEmpty == true
        ? _wordData!.badge
        : (dictWord?.badge ?? '');
    final ipa = _wordData?.ipa.isNotEmpty == true
        ? _wordData!.ipa
        : (dictWord?.ipa ?? '');

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            wordText,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              letterSpacing: 2,
              fontSize: 20,
              color: Colors.white,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (badge.isNotEmpty) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.cyanAccent.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.cyanAccent.withOpacity(0.4)),
            ),
            child: Text(
              badge,
              style: const TextStyle(
                color: Colors.cyanAccent,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
        if (ipa.isNotEmpty) ...[
          const SizedBox(width: 6),
          Text(
            '/$ipa/',
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 12,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
        if (rank != null) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.purpleAccent.withOpacity(0.2),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.purpleAccent.withOpacity(0.5)),
            ),
            child: Text(
              '#$rank',
              style: TextStyle(
                color: Colors.purpleAccent.shade100,
                fontSize: 12,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildErrorScaffold(ThemeData theme) {
    final wordName =
        (widget.wordText ??
                DatabaseService.getWordById(widget.wordId)?.text ??
                'Word')
            .toUpperCase();
    final isNetworkError =
        _error.toLowerCase().contains('socket') ||
        _error.toLowerCase().contains('timeout') ||
        _error.toLowerCase().contains('handshake') ||
        _error.toLowerCase().contains('clientexception') ||
        _error.toLowerCase().contains('failed host lookup') ||
        _error.toLowerCase().contains('connection');

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      extendBodyBehindAppBar: true,
      extendBody: true,
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(
          kToolbarHeight +
              (defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0),
        ),
        child: Padding(
          padding: EdgeInsets.only(
            top: defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0,
          ),
          child: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            leading: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              tooltip: AppStrings.t('Back', 'Retour'),
              onPressed: () => Navigator.maybePop(context),
            ),
            title: _buildAppBarTitle(),
          ),
        ),
      ),
      bottomNavigationBar:
          widget.bottomNavigationBarOverride ?? _buildBottomActions(),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [theme.scaffoldBackgroundColor, const Color(0xFF1E1B4B)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 120),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 500),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withOpacity(0.12),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.redAccent.withOpacity(0.3),
                        ),
                      ),
                      child: const Icon(
                        Icons.cloud_off_rounded,
                        size: 54,
                        color: Colors.redAccent,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Text(
                      isNetworkError
                          ? 'Connection Issue'
                          : 'Failed to Load Word',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      isNetworkError
                          ? 'Unable to connect to the word CDN server. Please check your internet connection or VPN and tap retry.'
                          : 'An unexpected issue occurred while fetching content for "$wordName".',
                      style: const TextStyle(
                        fontSize: 14,
                        color: Colors.white70,
                        height: 1.4,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.black38,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Text(
                        _error,
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                          color: Colors.white38,
                        ),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => Navigator.maybePop(context),
                          icon: const Icon(Icons.arrow_back, size: 18),
                          label: Text(AppStrings.t('Go Back', 'Retour')),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white70,
                            side: const BorderSide(color: Colors.white24),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        ElevatedButton.icon(
                          onPressed: () {
                            setState(() {
                              _isLoading = true;
                              _error = '';
                            });
                            _loadData();
                            _fetchTranslation();
                          },
                          icon: const Icon(Icons.refresh, size: 18),
                          label: Text(AppStrings.t('Retry', 'Réessayer')),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: theme.colorScheme.primary,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            elevation: 0,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_error.isNotEmpty && _wordData == null) {
      return _buildErrorScaffold(theme);
    }

    final data = _wordData;

    final List<String> availableImages = data?.allImageUrls ?? const [];
    final String? preferredUrl = ProgressService().getPreferredImage(
      widget.wordId,
    );
    final Map<String, String> senseOverrides =
        ProgressService().getSenseImageOverridesForWord(widget.wordId);
    final List<String> orderedImages = List<String>.from(availableImages);
    if (preferredUrl != null && orderedImages.contains(preferredUrl)) {
      orderedImages.remove(preferredUrl);
      orderedImages.insert(0, preferredUrl);
    }
    if (data != null) {
      _ensureSenseCardKeys(data.senses.length);
    }

    return Scaffold(
      extendBodyBehindAppBar: true,
      extendBody: true,
      bottomNavigationBar:
          widget.bottomNavigationBarOverride ?? _buildBottomActions(),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [theme.scaffoldBackgroundColor, Color(0xFF1E1B4B)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 800),
              child: Focus(
                autofocus: true,
                onKeyEvent: (node, event) {
                  if (event is KeyDownEvent) {
                    if (event.logicalKey == LogicalKeyboardKey.escape) {
                      Navigator.maybePop(context);
                      return KeyEventResult.handled;
                    }
                    if (event.logicalKey == LogicalKeyboardKey.space) {
                      _playAudio(isQuebec: _lastIsQuebec, useGoogleTts: false);
                      return KeyEventResult.handled;
                    }
                  }
                  return KeyEventResult.ignored;
                },
                child: CustomScrollView(
                  physics: BouncingScrollPhysics(),
                  slivers: [
                    if (theme.platform == TargetPlatform.android ||
                        theme.platform == TargetPlatform.iOS) ...[
                      SliverAppBar(
                        pinned: false,
                        floating: true,
                        backgroundColor: theme.scaffoldBackgroundColor
                            .withOpacity(0.95),
                        surfaceTintColor: Colors.transparent,
                        elevation: 0,
                        title: _buildAppBarTitle(),
                      ),
                      SliverAppBar(
                        pinned: true,
                        floating: false,
                        primary: false,
                        automaticallyImplyLeading: false,
                        backgroundColor: theme.scaffoldBackgroundColor
                            .withOpacity(0.95),
                        surfaceTintColor: Colors.transparent,
                        elevation: 0,
                        toolbarHeight: 60,
                        titleSpacing: 0,
                        title: Container(
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              _buildAudioBtn(
                                '🇫🇷',
                                Icons.volume_up,
                                () => _playAudio(
                                  isQuebec: false,
                                  useGoogleTts: false,
                                ),
                                tooltip: 'FR Edge Neural',
                              ),
                              _buildAudioBtn(
                                '🇨🇦',
                                Icons.volume_up,
                                () => _playAudio(
                                  isQuebec: true,
                                  useGoogleTts: false,
                                ),
                                tooltip: 'CA Edge Neural',
                              ),
                              _buildAudioBtn(
                                '🇫🇷',
                                Icons.record_voice_over,
                                () => _playAudio(
                                  isQuebec: false,
                                  useGoogleTts: true,
                                ),
                                tooltip: 'FR Google TTS',
                              ),
                              _buildAudioBtn(
                                '🇨🇦',
                                Icons.record_voice_over,
                                () => _playAudio(
                                  isQuebec: true,
                                  useGoogleTts: true,
                                ),
                                tooltip: 'CA Google TTS',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ] else ...[
                      SliverAppBar(
                        pinned: false,
                        floating: true,
                        backgroundColor: theme.scaffoldBackgroundColor
                            .withOpacity(0.95),
                        elevation: 0,
                        title: _buildAppBarTitle(),
                        actions: [
                          TextButton(
                            onPressed: () => _playAudio(
                              isQuebec: false,
                              useGoogleTts: false,
                            ),
                            child: const Text('FR Edge'),
                          ),
                          TextButton(
                            onPressed: () => _playAudio(
                              isQuebec: true,
                              useGoogleTts: false,
                            ),
                            child: const Text('CA Edge'),
                          ),
                          TextButton(
                            onPressed: () => _playAudio(
                              isQuebec: false,
                              useGoogleTts: true,
                            ),
                            child: const Text('FR Google'),
                          ),
                          TextButton(
                            onPressed: () => _playAudio(
                              isQuebec: true,
                              useGoogleTts: true,
                            ),
                            child: const Text('CA Google'),
                          ),
                          const SizedBox(width: 8),
                        ],
                      ),
                    ],
                    if (_isLoading || data == null)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 120),
                        sliver: SliverToBoxAdapter(
                          child: _buildSkeletonBody(theme),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(24, 0, 24, 120),
                        sliver: SliverList(
                          delegate: SliverChildListDelegate([
                            if (_isCloudFallback) ...[
                              _buildCloudFallbackBanner(theme),
                              const SizedBox(height: 16),
                            ],
                            if (orderedImages.isNotEmpty) ...[
                              _WordHeroGallery(
                                wordId: widget.wordId,
                                wordData: data,
                                senses: data.senses,
                                senseOverrides: senseOverrides,
                                images: orderedImages,
                                preferredUrl: preferredUrl,
                                onPreferredChanged: () {
                                  if (mounted) setState(() {});
                                },
                                onJumpToSense: _jumpToSense,
                                onAttachToMeaning: (url) =>
                                    _showAttachToMeaningSheet(url, data),
                              ),
                              const SizedBox(height: 28),
                            ],
                            if (_translatedWord != null &&
                                _translatedWord!.isNotEmpty) ...[
                              Align(
                                alignment: Alignment.centerLeft,
                                child: Container(
                                  margin: const EdgeInsets.only(bottom: 20),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.teal.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: Colors.tealAccent.withOpacity(0.3),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.translate,
                                        color: Colors.tealAccent,
                                        size: 16,
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          _translatedWord!,
                                          style: const TextStyle(
                                            color: Colors.tealAccent,
                                            fontSize: 16,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            if (data.usage.isNotEmpty) ...[
                              Container(
                                margin: const EdgeInsets.only(bottom: 24),
                                padding: const EdgeInsets.all(16),
                                decoration: BoxDecoration(
                                  color: Colors.amber.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: Colors.amber.withOpacity(0.3),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.info_outline,
                                          color: Colors.amber,
                                          size: 20,
                                        ),
                                        SizedBox(width: 8),
                                        Text(
                                          AppStrings.t('Usage Note', 'Note d\'usage'),
                                          style: TextStyle(
                                            color: Colors.amber,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                    SizedBox(height: 8),
                                    HighlightText(
                                      text: data.usage,
                                      selfWord:
                                          widget.wordText?.toLowerCase() ?? '',
                                      learningWords: _learningWords,
                                      onWordTap: _onWordTap,
                                      normalStyle: TextStyle(
                                        color: Colors.white,
                                        fontSize: 15,
                                        height: 1.4,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            Row(
                              key: _definitionsSectionKey,
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  AppStrings.t('Definitions', 'Définitions'),
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                                Row(
                                  children: [
                                    IconButton(
                                      icon: Icon(Icons.view_list),
                                      tooltip: AppStrings.t('List view', 'Vue liste'),
                                      visualDensity: VisualDensity.compact,
                                      color: _cardLayout == WordCardLayout.list
                                          ? theme.colorScheme.primary
                                          : Colors.white54,
                                      onPressed: () =>
                                          _setCardLayout(WordCardLayout.list),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.grid_view),
                                      tooltip: AppStrings.t('Grid view', 'Vue grille'),
                                      visualDensity: VisualDensity.compact,
                                      color: _cardLayout == WordCardLayout.grid
                                          ? theme.colorScheme.primary
                                          : Colors.white54,
                                      onPressed: () =>
                                          _setCardLayout(WordCardLayout.grid),
                                    ),
                                    IconButton(
                                      icon: Icon(Icons.view_carousel),
                                      tooltip: AppStrings.t('Slide view', 'Vue diaporama'),
                                      visualDensity: VisualDensity.compact,
                                      color: _cardLayout == WordCardLayout.slide
                                          ? theme.colorScheme.primary
                                          : Colors.white54,
                                      onPressed: () =>
                                          _setCardLayout(WordCardLayout.slide),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            SizedBox(height: 16),
                            if (_cardLayout == WordCardLayout.grid)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (
                                          int i = 0;
                                          i < data.senses.length;
                                          i += 2
                                        )
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 16,
                                            ),
                                            child: KeyedSubtree(
                                              key: _senseCardKeys[i],
                                              child: _buildSenseCard(
                                                data.senses[i],
                                                theme,
                                                data: data,
                                                senseIndex: i,
                                                senseOverrides: senseOverrides,
                                                preferredUrl: preferredUrl,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  SizedBox(width: 16),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (
                                          int i = 1;
                                          i < data.senses.length;
                                          i += 2
                                        )
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 16,
                                            ),
                                            child: KeyedSubtree(
                                              key: _senseCardKeys[i],
                                              child: _buildSenseCard(
                                                data.senses[i],
                                                theme,
                                                data: data,
                                                senseIndex: i,
                                                senseOverrides: senseOverrides,
                                                preferredUrl: preferredUrl,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              )
                            else if (_cardLayout == WordCardLayout.slide)
                              SlidingCardsView(
                                key: _sensesSlideKey,
                                itemCount: data.senses.length,
                                itemBuilder: (context, index) =>
                                    _buildSenseCard(
                                      data.senses[index],
                                      theme,
                                      data: data,
                                      senseIndex: index,
                                      senseOverrides: senseOverrides,
                                      preferredUrl: preferredUrl,
                                    ),
                              )
                            else
                              ...data.senses.asMap().entries.map(
                                (entry) => Padding(
                                  padding: const EdgeInsets.only(bottom: 24.0),
                                  child: KeyedSubtree(
                                    key: _senseCardKeys[entry.key],
                                    child: _buildSenseCard(
                                      entry.value,
                                      theme,
                                      data: data,
                                      senseIndex: entry.key,
                                      senseOverrides: senseOverrides,
                                      preferredUrl: preferredUrl,
                                    ),
                                  ),
                                ),
                              ),

                            if (data.senses.any((s) => s.tips.isNotEmpty)) ...[
                              SizedBox(height: 32),
                              Text(
                                AppStrings.t('Pro Tips', 'Conseils'),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 16),
                              if (_cardLayout == WordCardLayout.grid)
                                ...() {
                                  final tips = data.senses
                                      .expand((sense) => sense.tips)
                                      .toList();
                                  return [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              for (
                                                int i = 0;
                                                i < tips.length;
                                                i += 2
                                              )
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        bottom: 16,
                                                      ),
                                                  child: _buildTipCard(tips[i]),
                                                ),
                                            ],
                                          ),
                                        ),
                                        SizedBox(width: 16),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              for (
                                                int i = 1;
                                                i < tips.length;
                                                i += 2
                                              )
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        bottom: 16,
                                                      ),
                                                  child: _buildTipCard(tips[i]),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ];
                                }()
                              else if (_cardLayout == WordCardLayout.slide)
                                ...() {
                                  final tips = data.senses
                                      .expand((sense) => sense.tips)
                                      .toList();
                                  return [
                                    SlidingCardsView(
                                      itemCount: tips.length,
                                      itemBuilder: (context, index) =>
                                          _buildTipCard(tips[index]),
                                    ),
                                  ];
                                }()
                              else
                                ...data.senses
                                    .expand((sense) => sense.tips)
                                    .map(
                                      (tip) => Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 16,
                                        ),
                                        child: _buildTipCard(tip),
                                      ),
                                    ),
                            ],

                            if (data.collocations.isNotEmpty) ...[
                              SizedBox(height: 32),
                              Text(
                                AppStrings.t('Often used with', 'Souvent utilisé avec'),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 16),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: data.collocations
                                    .map(
                                      (c) => Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withOpacity(0.05),
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                          border: Border.all(
                                            color: Colors.white24,
                                          ),
                                        ),
                                        child: Text(
                                          c,
                                          style: TextStyle(
                                            color: Colors.white70,
                                          ),
                                        ),
                                      ),
                                    )
                                    .toList(),
                              ),
                            ],

                            if (data.phrases.isNotEmpty) ...[
                              SizedBox(height: 32),
                              Text(
                                AppStrings.t('Phrases & Idioms', 'Expressions'),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 16),
                              ...data.phrases
                                  .map(
                                    (phrase) => Container(
                                      margin: EdgeInsets.only(bottom: 12),
                                      padding: EdgeInsets.all(16),
                                      decoration: BoxDecoration(
                                        color: Colors.white.withOpacity(0.02),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: Colors.white12,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          HighlightText(
                                            text: phrase.doText,
                                            selfWord:
                                                widget.wordText
                                                    ?.toLowerCase() ??
                                                '',
                                            learningWords: _learningWords,
                                            onWordTap: _onWordTap,
                                            normalStyle: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 16,
                                              color: Colors.white,
                                            ),
                                          ),
                                          if (phrase.de.isNotEmpty) ...[
                                            SizedBox(height: 6),
                                            HighlightText(
                                              text: phrase.de,
                                              selfWord:
                                                  widget.wordText
                                                      ?.toLowerCase() ??
                                                  '',
                                              learningWords: _learningWords,
                                              onWordTap: _onWordTap,
                                              normalStyle: TextStyle(
                                                color: Colors.white70,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ],
                                          if (phrase.ex.isNotEmpty) ...[
                                            SizedBox(height: 8),
                                            HighlightText(
                                              text: '"${phrase.ex}"',
                                              selfWord:
                                                  widget.wordText
                                                      ?.toLowerCase() ??
                                                  '',
                                              learningWords: _learningWords,
                                              onWordTap: _onWordTap,
                                              normalStyle: TextStyle(
                                                fontStyle: FontStyle.italic,
                                                color: Colors.white54,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  )
                                  .toList(),
                            ],

                            if (data.compounds.isNotEmpty) ...[
                              SizedBox(height: 32),
                              Text(
                                'Compound Words',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 16),
                              ...data.compounds
                                  .map(
                                    (comp) => Container(
                                      margin: EdgeInsets.only(bottom: 12),
                                      padding: EdgeInsets.all(16),
                                      decoration: BoxDecoration(
                                        color: Colors.white.withOpacity(0.02),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: Colors.white12,
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          HighlightText(
                                            text: comp.doText,
                                            selfWord:
                                                widget.wordText
                                                    ?.toLowerCase() ??
                                                '',
                                            learningWords: _learningWords,
                                            onWordTap: _onWordTap,
                                            normalStyle: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 16,
                                              color: Colors.white,
                                            ),
                                          ),
                                          if (comp.de.isNotEmpty) ...[
                                            SizedBox(height: 6),
                                            HighlightText(
                                              text: comp.de,
                                              selfWord:
                                                  widget.wordText
                                                      ?.toLowerCase() ??
                                                  '',
                                              learningWords: _learningWords,
                                              onWordTap: _onWordTap,
                                              normalStyle: TextStyle(
                                                color: Colors.white70,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ],
                                          if (comp.ex.isNotEmpty) ...[
                                            SizedBox(height: 8),
                                            HighlightText(
                                              text: '"${comp.ex}"',
                                              selfWord:
                                                  widget.wordText
                                                      ?.toLowerCase() ??
                                                  '',
                                              learningWords: _learningWords,
                                              onWordTap: _onWordTap,
                                              normalStyle: TextStyle(
                                                fontStyle: FontStyle.italic,
                                                color: Colors.white54,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  )
                                  .toList(),
                            ],

                            if (data.comparisons.isNotEmpty)
                              CompareWithSection(
                                comparisons: data.comparisons,
                                selfWord: widget.wordText?.toLowerCase() ?? '',
                                learningWords: _learningWords,
                                onWordTap: _onWordTap,
                                buildAudioButton: _buildInlineAudioButton,
                              ),

                            // Extended Content (Wisdom, Facts, Quotes, Videos)
                            ...() {
                              final bool hasExtendedContent =
                                  data.wisdom.isNotEmpty ||
                                  data.facts.isNotEmpty ||
                                  data.quotes.isNotEmpty ||
                                  data.videos.isNotEmpty;
                              if (!hasExtendedContent) return <Widget>[];

                              if (_isShuffledContent) {
                                final quotes = List.from(data.quotes)
                                  ..shuffle(
                                    math.Random(
                                      widget.wordId + _shuffleSeedOffset,
                                    ),
                                  );
                                final wisdoms = List.from(data.wisdom)
                                  ..shuffle(
                                    math.Random(
                                      widget.wordId + 1 + _shuffleSeedOffset,
                                    ),
                                  );
                                final videos = List.from(data.videos)
                                  ..shuffle(
                                    math.Random(
                                      widget.wordId + 2 + _shuffleSeedOffset,
                                    ),
                                  );
                                final facts = List.from(data.facts)
                                  ..shuffle(
                                    math.Random(
                                      widget.wordId + 3 + _shuffleSeedOffset,
                                    ),
                                  );

                                final List<Widget> items = [];
                                int qIdx = 0, wIdx = 0, vIdx = 0, fIdx = 0;
                                while (qIdx < quotes.length ||
                                    wIdx < wisdoms.length ||
                                    vIdx < videos.length ||
                                    fIdx < facts.length) {
                                  if (qIdx < quotes.length) {
                                    items.add(
                                      _buildQuoteCard(quotes[qIdx++], theme),
                                    );
                                  }
                                  if (wIdx < wisdoms.length) {
                                    items.add(
                                      _buildWisdomCard(wisdoms[wIdx++], theme),
                                    );
                                  }
                                  if (vIdx < videos.length) {
                                    items.add(
                                      _buildVideoCard(videos[vIdx++], theme),
                                    );
                                  }
                                  if (fIdx < facts.length) {
                                    items.add(
                                      _buildFactCard(
                                        facts[fIdx++],
                                        theme,
                                        showBadge: true,
                                      ),
                                    );
                                  }
                                }

                                return <Widget>[
                                  const SizedBox(height: 32),
                                  _buildExtendedContentHeader(theme, 'Explore'),
                                  const SizedBox(height: 16),
                                  ...items,
                                ];
                              } else {
                                // Grouped Mode
                                bool headerShown = false;
                                final List<Widget> grouped = [];

                                if (data.wisdom.isNotEmpty) {
                                  grouped.add(const SizedBox(height: 32));
                                  grouped.add(
                                    _buildExtendedContentHeader(
                                      theme,
                                      'Wisdom',
                                    ),
                                  );
                                  grouped.add(const SizedBox(height: 16));
                                  for (var w in data.wisdom) {
                                    grouped.add(_buildWisdomCard(w, theme));
                                  }
                                  headerShown = true;
                                }

                                if (data.facts.isNotEmpty) {
                                  grouped.add(const SizedBox(height: 32));
                                  if (!headerShown) {
                                    grouped.add(
                                      _buildExtendedContentHeader(
                                        theme,
                                        'Did you know?',
                                      ),
                                    );
                                    headerShown = true;
                                  } else {
                                    grouped.add(
                                      Text(
                                        'Did you know?',
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                              color: Colors.white,
                                            ),
                                      ),
                                    );
                                  }
                                  grouped.add(const SizedBox(height: 16));
                                  for (var f in data.facts) {
                                    grouped.add(
                                      _buildFactCard(
                                        f,
                                        theme,
                                        showBadge: false,
                                      ),
                                    );
                                  }
                                }

                                if (data.quotes.isNotEmpty) {
                                  grouped.add(const SizedBox(height: 32));
                                  if (!headerShown) {
                                    grouped.add(
                                      _buildExtendedContentHeader(
                                        theme,
                                        AppStrings.t(
                                          'Famous Quotes',
                                          'Citations célèbres',
                                        ),
                                      ),
                                    );
                                    headerShown = true;
                                  } else {
                                    grouped.add(
                                      Text(
                                        AppStrings.t(
                                          'Famous Quotes',
                                          'Citations célèbres',
                                        ),
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                              color: Colors.white,
                                            ),
                                      ),
                                    );
                                  }
                                  grouped.add(const SizedBox(height: 16));
                                  for (var q in data.quotes) {
                                    grouped.add(_buildQuoteCard(q, theme));
                                  }
                                }

                                if (data.audioSentences.isNotEmpty) {
                                  grouped.add(const SizedBox(height: 32));
                                  if (!headerShown) {
                                    grouped.add(
                                      _buildExtendedContentHeader(
                                        theme,
                                        AppStrings.t(
                                          'Native Audio Examples',
                                          'Exemples audio natifs',
                                        ),
                                      ),
                                    );
                                    headerShown = true;
                                  } else {
                                    grouped.add(
                                      Text(
                                        AppStrings.t(
                                          'Native Audio Examples',
                                          'Exemples audio natifs',
                                        ),
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                              color: Colors.white,
                                            ),
                                      ),
                                    );
                                  }
                                  grouped.add(const SizedBox(height: 16));
                                  for (var idx = 0; idx < data.audioSentences.length; idx++) {
                                    final sent = data.audioSentences[idx];
                                    final audioId = 'tatoeba_${sent.id}_$idx';
                                    final isPlaying = _currentlyPlayingTextId == audioId;
                                    grouped.add(
                                      Container(
                                        margin: const EdgeInsets.only(bottom: 12),
                                        padding: const EdgeInsets.all(16),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withOpacity(0.05),
                                          borderRadius: BorderRadius.circular(16),
                                          border: Border.all(
                                            color: isPlaying
                                                ? Colors.cyanAccent.withOpacity(0.6)
                                                : Colors.white12,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            IconButton(
                                              icon: Icon(
                                                isPlaying ? Icons.stop_circle : Icons.play_circle_fill,
                                                color: Colors.cyanAccent,
                                                size: 32,
                                              ),
                                              onPressed: () async {
                                                if (isPlaying) {
                                                  await _audioPlayer.stop();
                                                  if (mounted) {
                                                    setState(() => _currentlyPlayingTextId = null);
                                                  }
                                                  return;
                                                }
                                                await _audioPlayer.stop();
                                                if (mounted) {
                                                  setState(() {
                                                    _currentlyPlayingTextId = audioId;
                                                    _isSentenceLoading = true;
                                                  });
                                                }
                                                try {
                                                  String? path = sent.audioUrl.isNotEmpty
                                                      ? await WordApiService.getNativeSentenceAudioPath(
                                                          widget.wordId,
                                                          sent.audioUrl,
                                                        )
                                                      : null;
                                                  path ??= await WordApiService.getSentenceAudioPath(
                                                    sent.text,
                                                    isQuebec: _lastIsQuebec,
                                                  );
                                                  if (path.isNotEmpty) {
                                                    if (path.startsWith('http') || path.startsWith('data:')) {
                                                      await _audioPlayer.play(UrlSource(path));
                                                    } else {
                                                      await _audioPlayer.play(DeviceFileSource(path));
                                                    }
                                                  }
                                                } catch (_) {
                                                  if (mounted) {
                                                    setState(() => _currentlyPlayingTextId = null);
                                                  }
                                                } finally {
                                                  if (mounted) {
                                                    setState(() => _isSentenceLoading = false);
                                                  }
                                                }
                                              },
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  HighlightText(
                                                    text: sent.text,
                                                    selfWord: data.word,
                                                    learningWords: _learningWords,
                                                    normalStyle: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 15,
                                                      height: 1.4,
                                                    ),
                                                    onWordTap: _onWordTap,
                                                  ),
                                                  if (sent.speaker.isNotEmpty) ...[
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      'Tatoeba · ${sent.speaker}',
                                                      style: const TextStyle(
                                                        color: Colors.white38,
                                                        fontSize: 11,
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  }
                                }

                                if (data.videos.isNotEmpty) {
                                  grouped.add(const SizedBox(height: 32));
                                  if (!headerShown) {
                                    grouped.add(
                                      _buildExtendedContentHeader(
                                        theme,
                                        AppStrings.t(
                                          'Video Clips',
                                          'Extraits vidéo',
                                        ),
                                      ),
                                    );
                                    headerShown = true;
                                  } else {
                                    grouped.add(
                                      Text(
                                        AppStrings.t(
                                          'Video Clips',
                                          'Extraits vidéo',
                                        ),
                                        style: theme.textTheme.titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                              color: Colors.white,
                                            ),
                                      ),
                                    );
                                  }
                                  grouped.add(const SizedBox(height: 16));
                                  for (var v in data.videos) {
                                    grouped.add(_buildVideoCard(v, theme));
                                  }
                                }

                                return grouped;
                              }
                            }(),

                            // Misspellings
                            if (data.misspellings.isNotEmpty) ...[
                              SizedBox(height: 48),
                              Center(
                                child: Text(
                                  'Common misspellings: ${data.misspellings.replaceAll('|', ', ')}',
                                  style: TextStyle(
                                    color: Colors.white38,
                                    fontSize: 13,
                                    fontStyle: FontStyle.italic,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              SizedBox(height: 16),
                            ],
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSkeletonBody(ThemeData theme) {
    final dictWord = DatabaseService.getWordById(widget.wordId);
    final localMeaning = dictWord?.meaning ?? '';

    return AnimatedBuilder(
      animation: _shimmerController,
      builder: (context, child) {
        final opacity = 0.15 + (_shimmerController.value * 0.20);
        final shimmerColor = Colors.white.withOpacity(opacity);
        final cardBg = Colors.white.withOpacity(0.04);
        final borderColor = Colors.white.withOpacity(0.08);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            if (_translatedWord != null && _translatedWord!.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Colors.teal.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.tealAccent.withOpacity(0.3)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.translate,
                      color: Colors.tealAccent,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _translatedWord!,
                        style: const TextStyle(
                          color: Colors.tealAccent,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 24),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        width: 100,
                        height: 24,
                        decoration: BoxDecoration(
                          color: shimmerColor,
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: shimmerColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (localMeaning.isNotEmpty)
                    Text(
                      localMeaning,
                      style: const TextStyle(
                        fontSize: 16,
                        color: Colors.white70,
                        height: 1.4,
                      ),
                    )
                  else ...[
                    Container(
                      width: double.infinity,
                      height: 16,
                      decoration: BoxDecoration(
                        color: shimmerColor,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Container(
                      width: 220,
                      height: 16,
                      decoration: BoxDecoration(
                        color: shimmerColor,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  Container(
                    width: double.infinity,
                    height: 180,
                    decoration: BoxDecoration(
                      color: shimmerColor,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Center(
                      child: Icon(
                        Icons.image_outlined,
                        size: 40,
                        color: Colors.white.withOpacity(0.15),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: borderColor),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 120,
                    height: 18,
                    decoration: BoxDecoration(
                      color: shimmerColor,
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    height: 14,
                    decoration: BoxDecoration(
                      color: shimmerColor,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: 200,
                    height: 14,
                    decoration: BoxDecoration(
                      color: shimmerColor,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildExtendedContentHeader(ThemeData theme, String title) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          title,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
        ),
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.view_agenda_outlined),
              tooltip: AppStrings.t('Grouped', 'Groupé'),
              visualDensity: VisualDensity.compact,
              color: !_isShuffledContent
                  ? theme.colorScheme.primary
                  : Colors.white54,
              onPressed: () => setState(() => _isShuffledContent = false),
            ),
            IconButton(
              icon: const Icon(Icons.shuffle_rounded),
              tooltip: _isShuffledContent ? AppStrings.t('Re-shuffle', 'Remélanger') : AppStrings.t('Shuffled', 'Mélangé'),
              visualDensity: VisualDensity.compact,
              color: _isShuffledContent
                  ? theme.colorScheme.primary
                  : Colors.white54,
              onPressed: () {
                setState(() {
                  if (_isShuffledContent) {
                    _shuffleSeedOffset++;
                  } else {
                    _isShuffledContent = true;
                  }
                });
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildWisdomCard(String w, ThemeData theme) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: const Border(
          left: BorderSide(color: Colors.blueAccent, width: 4),
        ),
        color: Colors.blueAccent.withOpacity(0.1),
      ),
      child: Row(
        children: [
          Expanded(
            child: HighlightText(
              text: '"$w"',
              selfWord: widget.wordText?.toLowerCase() ?? '',
              learningWords: _learningWords,
              onWordTap: _onWordTap,
              normalStyle: const TextStyle(
                fontStyle: FontStyle.italic,
                color: Colors.white,
                fontSize: 15,
                height: 1.4,
              ),
            ),
          ),
          _buildInlineAudioButton(w, 'wisdom_${w.hashCode}'),
        ],
      ),
    );
  }

  Widget _buildFactCard(String f, ThemeData theme, {bool showBadge = true}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: Colors.green.withOpacity(0.1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showBadge) ...[
            Row(
              children: [
                const Icon(
                  Icons.lightbulb_outline,
                  color: Colors.greenAccent,
                  size: 16,
                ),
                const SizedBox(width: 6),
                Text(
                  'Did you know?',
                  style: TextStyle(
                    color: Colors.greenAccent.shade100,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!showBadge) ...[
                const Icon(
                  Icons.lightbulb_outline,
                  color: Colors.greenAccent,
                  size: 20,
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Row(
                  children: [
                    Expanded(
                      child: HighlightText(
                        text: f,
                        selfWord: widget.wordText?.toLowerCase() ?? '',
                        learningWords: _learningWords,
                        onWordTap: _onWordTap,
                        normalStyle: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          height: 1.4,
                        ),
                      ),
                    ),
                    _buildInlineAudioButton(f, 'fact_${f.hashCode}'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuoteCard(WordQuote quote, ThemeData theme) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [theme.colorScheme.surface, Colors.black.withOpacity(0.2)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.format_quote_rounded,
                color: theme.colorScheme.primary,
                size: 32,
              ),
              const Spacer(),
              _buildInlineAudioButton(
                quote.text,
                'quote_${quote.text.hashCode}',
              ),
            ],
          ),
          const SizedBox(height: 8),
          HighlightText(
            text: '"${quote.text}"',
            selfWord: widget.wordText?.toLowerCase() ?? '',
            learningWords: _learningWords,
            onWordTap: _onWordTap,
            normalStyle: const TextStyle(
              fontStyle: FontStyle.italic,
              fontSize: 17,
              color: Colors.white,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              quote.imageUrl != null
                  ? ClipOval(
                      child: CachedMediaImage(
                        wordId: widget.wordId,
                        imageUrl: quote.imageUrl!,
                        width: 40,
                        height: 40,
                        fit: BoxFit.cover,
                      ),
                    )
                  : CircleAvatar(
                      backgroundColor: theme.colorScheme.secondary.withOpacity(
                        0.2,
                      ),
                      radius: 20,
                      child: Text(
                        quote.authorName.isNotEmpty ? quote.authorName[0] : '?',
                        style: TextStyle(
                          color: theme.colorScheme.secondary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      quote.authorName,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                        fontSize: 15,
                      ),
                    ),
                    if (quote.authorRole.isNotEmpty)
                      Text(
                        quote.authorRole,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVideoCard(WordVideo video, ThemeData theme) {
    final bool isPlaying = _playingVideo == video;

    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withOpacity(0.05)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.3),
            blurRadius: 10,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isPlaying) ...[
            Container(
              color: Colors.black.withOpacity(0.5),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    AppStrings.t('Playing Video', 'Lecture en cours'),
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton.icon(
                        onPressed: () => launchUrl(
                          Uri.parse(
                            'https://www.youtube.com/watch?v=${video.youtubeId}&t=${video.startTimeMs ~/ 1000}s',
                          ),
                          mode: LaunchMode.externalApplication,
                        ),
                        icon: const Icon(
                          Icons.open_in_browser,
                          color: Colors.blueAccent,
                          size: 20,
                        ),
                        label: Text(
                          AppStrings.t('Open in Browser', 'Ouvrir dans le navigateur'),
                          style: const TextStyle(color: Colors.blueAccent),
                        ),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: _closeVideo,
                        icon: const Icon(
                          Icons.close,
                          color: Colors.white,
                          size: 20,
                        ),
                        label: Text(
                          AppStrings.t('Close', 'Fermer'),
                          style: const TextStyle(color: Colors.white),
                        ),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                width: double.infinity,
                color: Colors.black,
                child: theme.platform == TargetPlatform.windows
                    ? (_webviewController != null &&
                              _webviewController!.value.isInitialized
                          ? Webview(_webviewController!)
                          : Center(
                              child: CircularProgressIndicator(
                                color: theme.colorScheme.primary,
                              ),
                            ))
                    : (_videoError != null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      _videoError!,
                                      style: const TextStyle(color: Colors.white70),
                                      textAlign: TextAlign.center,
                                    ),
                                    const SizedBox(height: 12),
                                    ElevatedButton.icon(
                                      onPressed: () => launchUrl(
                                        Uri.parse(
                                          'https://www.youtube.com/watch?v=${video.youtubeId}&t=${video.startTimeMs ~/ 1000}s',
                                        ),
                                        mode: LaunchMode.externalApplication,
                                      ),
                                      icon: const Icon(Icons.open_in_new, size: 18),
                                      label: Text(
                                        AppStrings.t(
                                          'Open in YouTube',
                                          'Ouvrir sur YouTube',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : _chewieController != null
                          ? Chewie(controller: _chewieController!)
                          : Center(
                              child: CircularProgressIndicator(
                                color: theme.colorScheme.primary,
                              ),
                            )),
              ),
            ),
          ] else ...[
            // Thumbnail view
            GestureDetector(
              onTap: () => _playVideo(video),
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CachedMediaImage(
                      wordId: widget.wordId,
                      imageUrl:
                          'https://img.youtube.com/vi/${video.youtubeId}/hqdefault.jpg',
                      fit: BoxFit.cover,
                    ),
                    Container(
                      color: Colors.black.withOpacity(0.4),
                      child: Center(
                        child: Icon(
                          Icons.play_circle_fill,
                          size: 64,
                          color: Colors.white.withOpacity(0.9),
                        ),
                      ),
                    ),
                    if (video.title.trim().isNotEmpty &&
                        video.title.trim() != 'Vidéo')
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 24, 12, 10),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withOpacity(0.82),
                              ],
                            ),
                          ),
                          child: Text(
                            video.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],

          // Synchronized & Highlighted Subtitles below the frame
          if (video.subtitles.isNotEmpty) _buildVideoSubtitles(video, theme),
        ],
      ),
    );
  }

  Widget _buildCloudFallbackBanner(ThemeData theme) {
    final signedOut = !EncryptionService.isInitialized;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: signedOut
            ? const Color(0xFF6366F1).withOpacity(0.16)
            : Colors.amber.withOpacity(0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: signedOut
              ? const Color(0xFF818CF8).withOpacity(0.45)
              : Colors.amberAccent.withOpacity(0.45),
        ),
      ),
      child: Row(
        children: [
          Icon(
            signedOut ? Icons.lock_outline_rounded : Icons.cloud_off_rounded,
            color: signedOut ? const Color(0xFFA5B4FC) : Colors.amberAccent,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              signedOut
                  ? AppStrings.t(
                      'Sign in to load full examples, idioms & audio from the cloud.',
                      'Connectez-vous pour charger tous les exemples, expressions et audios depuis le cloud.',
                    )
                  : AppStrings.t(
                      'Offline — connect to load full examples, idioms & images.',
                      'Hors ligne — connectez-vous pour charger les exemples, expressions et images.',
                    ),
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () async {
              if (signedOut) {
                await Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => LoginScreen()),
                );
                await AppFirebaseService.syncEncryptionKeysFromFirestore();
              }
              if (mounted) {
                setState(() {
                  _isLoading = true;
                  _error = '';
                });
                _loadData();
              }
            },
            child: Text(
              signedOut
                  ? AppStrings.t('Sign In', 'Se connecter')
                  : AppStrings.t('Retry', 'Réessayer'),
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSenseCard(
    WordSense sense,
    ThemeData theme, {
    required WordData data,
    int senseIndex = -1,
    Map<String, String> senseOverrides = const {},
    String? preferredUrl,
  }) {
    final List<String> senseImages = senseIndex >= 0
        ? data.imagesForSense(senseIndex, senseOverrides: senseOverrides)
        : (sense.imageUrls.isNotEmpty
            ? sense.imageUrls
            : (sense.imageUrl != null && sense.imageUrl!.trim().isNotEmpty
                ? [sense.imageUrl!.trim()]
                : const []));
    final bool isHighlighted =
        senseIndex >= 0 && _highlightedSenseIndex == senseIndex;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 280),
      padding: EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: isHighlighted
            ? Colors.cyan.withOpacity(0.08)
            : Colors.white.withOpacity(0.03),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isHighlighted
              ? Colors.cyanAccent.withOpacity(0.85)
              : Colors.white.withOpacity(0.05),
          width: isHighlighted ? 1.8 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (senseImages.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              child: _SenseImageGallery(
                wordId: widget.wordId,
                images: senseImages,
                preferredUrl: preferredUrl,
                onPreferredChanged: () {
                  if (mounted) setState(() {});
                },
                onAttachToMeaning: (url) =>
                    _showAttachToMeaningSheet(url, data),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: HighlightText(
                  text: sense.de,
                  selfWord: widget.wordText?.toLowerCase() ?? '',
                  learningWords: _learningWords,
                  onWordTap: _onWordTap,
                  leadingSpan: WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (senseIndex >= 0)
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.cyanAccent.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '#${senseIndex + 1}',
                              style: const TextStyle(
                                color: Colors.cyanAccent,
                                fontWeight: FontWeight.bold,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        if (sense.ty.trim().isNotEmpty)
                          Container(
                            margin: const EdgeInsets.only(right: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.secondary.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              sense.ty,
                              style: TextStyle(
                                color: theme.colorScheme.secondary,
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  normalStyle: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                    color: Colors.white,
                    height: 1.4,
                  ),
                ),
              ),
              _buildInlineAudioButton(sense.de, 'sense_${sense.de.hashCode}'),
            ],
          ),
          if (sense.ex.isNotEmpty) ...[
            SizedBox(height: 16),
            Container(
              padding: EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: theme.colorScheme.primary, width: 3),
                ),
                color: Colors.black.withOpacity(0.2),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: HighlightText(
                      text: '"${sense.ex}"',
                      selfWord: widget.wordText?.toLowerCase() ?? '',
                      learningWords: _learningWords,
                      onWordTap: _onWordTap,
                      normalStyle: TextStyle(
                        fontStyle: FontStyle.italic,
                        color: Colors.white70,
                        fontSize: 15,
                        height: 1.4,
                      ),
                    ),
                  ),
                  _buildInlineAudioButton(sense.ex, 'ex_${sense.ex.hashCode}'),
                ],
              ),
            ),
          ],
          if (sense.sy.isNotEmpty || sense.op.isNotEmpty) ...[
            SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (sense.sy.isNotEmpty)
                  ...sense.sy
                      .split(',')
                      .map(
                        (s) => Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.cyan.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.cyan.withOpacity(0.3),
                            ),
                          ),
                          child: Text(
                            s.trim(),
                            style: TextStyle(
                              color: Colors.cyanAccent,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                if (sense.op.isNotEmpty)
                  ...sense.op
                      .split(',')
                      .map(
                        (o) => Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.redAccent.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.redAccent.withOpacity(0.3),
                            ),
                          ),
                          child: Text(
                            o.trim(),
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTipCard(WordTip tip) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.purpleAccent.withOpacity(0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.purpleAccent.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (tip.imageUrl != null && tip.imageUrl!.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 16),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
              ),
              constraints: BoxConstraints(maxHeight: 300),
              child: SelectableImage(
                imageUrl: tip.imageUrl!,
                wordId: widget.wordId,
                onPreferredSelected: () => setState(() {}),
              ),
            ),
          Padding(
            padding: EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (tip.title.isNotEmpty)
                  Text(
                    tip.title,
                    style: TextStyle(
                      color: Colors.purpleAccent.shade200,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                if (tip.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8.0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: HighlightText(
                            text: tip.description,
                            selfWord: widget.wordText?.toLowerCase() ?? '',
                            learningWords: _learningWords,
                            onWordTap: _onWordTap,
                            normalStyle: TextStyle(
                              color: Colors.white,
                              height: 1.4,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        _buildInlineAudioButton(
                          tip.description,
                          'tip_desc_${tip.description.hashCode}',
                        ),
                      ],
                    ),
                  ),
                if (tip.example.isNotEmpty)
                  Container(
                    margin: EdgeInsets.only(top: 12),
                    padding: EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.2),
                      border: Border(
                        left: BorderSide(
                          color: Colors.purpleAccent.shade200,
                          width: 3,
                        ),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: HighlightText(
                            text: '"${tip.example}"',
                            selfWord: widget.wordText?.toLowerCase() ?? '',
                            learningWords: _learningWords,
                            onWordTap: _onWordTap,
                            normalStyle: TextStyle(
                              fontStyle: FontStyle.italic,
                              color: Colors.white70,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        _buildInlineAudioButton(
                          tip.example,
                          'tip_ex_${tip.example.hashCode}',
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatReviewTime(int times) {
    if (times >= ProgressService().stepIntervals.length) return "Mastered";
    final days = ProgressService().stepIntervals[times].inDays;

    if (days == 0) return '0 days';
    if (days >= 30) {
      int months = days ~/ 30;
      return '$months month${months > 1 ? 's' : ''}';
    } else if (days >= 7) {
      int weeks = days ~/ 7;
      return '$weeks week${weeks > 1 ? 's' : ''}';
    } else {
      return '$days day${days > 1 ? 's' : ''}';
    }
  }

  Widget? _buildBottomActions() {
    if (_isKnown) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 800),
              child: Container(
                margin: EdgeInsets.fromLTRB(24, 0, 24, 24),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.03),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withOpacity(0.05)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => Navigator.pop(context),
                        borderRadius: BorderRadius.horizontal(
                          left: Radius.circular(20),
                        ),
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.check_circle, color: Colors.cyan),
                              SizedBox(width: 8),
                              Text(
                                'Already Known',
                                style: TextStyle(
                                  color: Colors.cyan,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(width: 1, height: 30, color: Colors.white12),
                    PopupMenuButton<String>(
                      offset: Offset(0, -60),
                      onSelected: (value) async {
                        if (value == 'learn') {
                          await ProgressService().markAsToLearn(widget.wordId);
                          setState(() {
                            _isKnown = false;
                            _isQueued = true;
                            _progress = null;
                          });
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'learn',
                          child: Text(AppStrings.t('Move to should learn', 'Déplacer vers À apprendre')),
                        ),
                      ],
                      icon: Icon(Icons.keyboard_arrow_down, color: Colors.cyan),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (_isQueued) {
      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 800),
              child: Container(
                margin: EdgeInsets.fromLTRB(24, 0, 24, 24),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.03),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withOpacity(0.05)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => Navigator.pop(context),
                        borderRadius: BorderRadius.horizontal(
                          left: Radius.circular(20),
                        ),
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.queue_play_next,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              SizedBox(width: 8),
                              Text(
                                'In Learning Queue',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Container(width: 1, height: 30, color: Colors.white12),
                    PopupMenuButton<String>(
                      offset: Offset(0, -60),
                      onSelected: (value) async {
                        if (value == 'known') {
                          await ProgressService().markAsKnown(widget.wordId);
                          setState(() {
                            _isKnown = true;
                            _isQueued = false;
                            _progress = null;
                          });
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'known',
                          child: Text(AppStrings.t('Mark as Known', 'Marquer comme connu')),
                        ),
                      ],
                      icon: Icon(
                        Icons.keyboard_arrow_down,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (_progress != null) {
      // In learning process
      final times = _progress!.rememberCount;
      final totalSteps = 11; // Based on stepIntervals max step 11

      final reviewText = 'Review in ${_formatReviewTime(times)}';

      return SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 800),
              child: Container(
                margin: EdgeInsets.fromLTRB(24, 0, 24, 24),
                padding: EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.05),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withOpacity(0.08)),
                ),
                child: Row(
                  children: [
                    // Progress visual
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.check_circle,
                                color: Colors.cyan,
                                size: 20,
                              ),
                              SizedBox(width: 6),
                              Text(
                                '$times times',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: 12),
                          Row(
                            children: List.generate(totalSteps, (index) {
                              return Expanded(
                                child: Container(
                                  height: 6,
                                  margin: EdgeInsets.only(right: 4),
                                  decoration: BoxDecoration(
                                    color: index < times
                                        ? Colors.cyan
                                        : Colors.white24,
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              );
                            }),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: 20),
                    // Review button
                    Container(
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          InkWell(
                            onTap: () {
                              Navigator.pop(context); // Act like back button
                            },
                            borderRadius: BorderRadius.horizontal(
                              left: Radius.circular(12),
                            ),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              child: Text(
                                reviewText,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 20,
                            color: Colors.white24,
                          ),
                          PopupMenuButton<String>(
                            offset: Offset(0, -100),
                            onSelected: (value) async {
                              if (value == 'known') {
                                await ProgressService().markAsKnown(
                                  widget.wordId,
                                );
                                setState(() {
                                  _isKnown = true;
                                  _isQueued = false;
                                  _progress = null;
                                });
                              } else if (value == 'learn') {
                                await ProgressService().markAsToLearn(
                                  widget.wordId,
                                );
                                setState(() {
                                  _isKnown = false;
                                  _isQueued = true;
                                  _progress = null;
                                });
                              }
                            },
                            itemBuilder: (context) => [
                              PopupMenuItem(
                                value: 'known',
                                child: Text(AppStrings.t('Mark as Known', 'Marquer comme connu')),
                              ),
                              PopupMenuItem(
                                value: 'learn',
                                child: Text(AppStrings.t('Move to should learn', 'Déplacer vers À apprendre')),
                              ),
                            ],
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 12,
                              ),
                              child: Icon(
                                Icons.keyboard_arrow_down,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Not known, not learning yet
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 800),
            child: Container(
              margin: EdgeInsets.fromLTRB(24, 0, 24, 24),
              padding: EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.03),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: Colors.white.withOpacity(0.05)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () async {
                        await ProgressService().addWordToLearn(widget.wordId);
                        if (mounted) {
                          setState(() {
                            _isQueued = true;
                          });
                        }
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.primary,
                        padding: EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        elevation: 0,
                      ),
                      child: Text(
                        AppStrings.t('Should Learn', 'À apprendre'),
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 16),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () async {
                        await ProgressService().markAsKnown(widget.wordId);
                        setState(() {
                          _isKnown = true;
                        });
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.cyan.withOpacity(0.15),
                        foregroundColor: Colors.cyanAccent,
                        padding: EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        elevation: 0,
                      ),
                      child: Text(
                        AppStrings.t('Already Knew', 'Déjà connu'),
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void _openImageLightbox(
  BuildContext context,
  int wordId,
  List<String> images,
  int initialIndex,
) {
  if (images.isEmpty) return;
  final safeStart = initialIndex.clamp(0, images.length - 1);
  showDialog(
    context: context,
    barrierColor: Colors.black.withOpacity(0.92),
    builder: (dialogCtx) {
      final lbController = PageController(initialPage: safeStart);
      int activeIdx = safeStart;
      return StatefulBuilder(
        builder: (ctx, setDialogState) {
          return Dialog.fullscreen(
            backgroundColor: Colors.transparent,
            child: Stack(
              children: [
                PageView.builder(
                  controller: lbController,
                  itemCount: images.length,
                  onPageChanged: (idx) {
                    setDialogState(() => activeIdx = idx);
                  },
                  itemBuilder: (_, idx) => InteractiveViewer(
                    minScale: 1,
                    maxScale: 4,
                    child: Center(
                      child: CachedMediaImage(
                        wordId: wordId,
                        imageUrl: images[idx],
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 20,
                  right: 20,
                  child: IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: Colors.white,
                      size: 28,
                    ),
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black54,
                    ),
                    onPressed: () => Navigator.of(dialogCtx).pop(),
                  ),
                ),
                if (images.length >= 2)
                  Positioned(
                    top: 26,
                    left: 20,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${activeIdx + 1} / ${images.length}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
    },
  );
}

class _WordHeroGallery extends StatefulWidget {
  final int wordId;
  final WordData wordData;
  final List<WordSense> senses;
  final Map<String, String> senseOverrides;
  final List<String> images;
  final String? preferredUrl;
  final VoidCallback onPreferredChanged;
  final void Function(int senseIndex) onJumpToSense;
  final void Function(String imageUrl) onAttachToMeaning;

  const _WordHeroGallery({
    required this.wordId,
    required this.wordData,
    required this.senses,
    required this.senseOverrides,
    required this.images,
    required this.preferredUrl,
    required this.onPreferredChanged,
    required this.onJumpToSense,
    required this.onAttachToMeaning,
  });

  @override
  State<_WordHeroGallery> createState() => _WordHeroGalleryState();
}

class _WordHeroGalleryState extends State<_WordHeroGallery> {
  late PageController _pageController;
  final Set<String> _failedUrls = {};
  int _currentIndex = 0;

  List<String> get _visibleImages =>
      widget.images.where((u) => !_failedUrls.contains(u)).toList();

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
  }

  @override
  void didUpdateWidget(covariant _WordHeroGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wordId != widget.wordId) {
      _failedUrls.clear();
    }
    final vis = _visibleImages;
    if (_currentIndex >= vis.length) {
      _currentIndex = 0;
      if (_pageController.hasClients && vis.isNotEmpty) {
        _pageController.jumpToPage(0);
      }
    }
  }

  void _markFailed(String url) {
    if (!mounted) return;
    if (_failedUrls.add(url)) {
      setState(() {
        final remaining = _visibleImages.length;
        if (remaining > 0 && _currentIndex >= remaining) {
          _currentIndex = remaining - 1;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(_currentIndex);
          }
        }
      });
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final images = _visibleImages;
    if (images.isEmpty) return const SizedBox.shrink();
    final safeIndex = _currentIndex.clamp(0, images.length - 1);
    final hasMultiple = images.length >= 2;
    final currentUrl = images[safeIndex];
    final isPreferred = widget.preferredUrl == currentUrl;
    final int? linkedSenseIdx = widget.wordData.senseIndexForImage(
      currentUrl,
      senseOverrides: widget.senseOverrides,
    );
    final double heroHeight =
        MediaQuery.of(context).size.width >= 600 ? 440 : 350;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: heroHeight,
          width: double.infinity,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(color: Colors.black.withOpacity(0.18)),
                PageView.builder(
                  controller: _pageController,
                  itemCount: images.length,
                  onPageChanged: (idx) {
                    setState(() => _currentIndex = idx);
                  },
                  itemBuilder: (_, idx) {
                    final url = images[idx];
                    return GestureDetector(
                      onTap: () => _openImageLightbox(
                        context,
                        widget.wordId,
                        images,
                        idx,
                      ),
                      child: CachedMediaImage(
                        wordId: widget.wordId,
                        imageUrl: url,
                        width: double.infinity,
                        fit: BoxFit.contain,
                        onLoadFailed: () => _markFailed(url),
                        errorBuilder: (context, error, stackTrace) => Container(
                          width: double.infinity,
                          color: Colors.grey.withOpacity(0.1),
                          child: const Icon(
                            Icons.broken_image,
                            color: Colors.grey,
                            size: 40,
                          ),
                        ),
                      ),
                    );
                  },
                ),
                // Top-left Preferred Cover star & Attach-to-Meaning buttons
                Positioned(
                  top: 10,
                  left: 10,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Tooltip(
                        message: AppStrings.t(
                          'Set as cover image',
                          'Définir comme image principale',
                        ),
                        child: Material(
                          color: Colors.black.withOpacity(0.55),
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () async {
                              await ProgressService().setPreferredImage(
                                widget.wordId,
                                currentUrl,
                              );
                              widget.onPreferredChanged();
                            },
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Icon(
                                isPreferred
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                color: isPreferred ? Colors.amber : Colors.white,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.senses.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Tooltip(
                          message: AppStrings.t(
                            'Attach to meaning',
                            'Associer à un sens',
                          ),
                          child: Material(
                            color: Colors.black.withOpacity(0.55),
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () =>
                                  widget.onAttachToMeaning(currentUrl),
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Icon(
                                  Icons.link_rounded,
                                  color: linkedSenseIdx != null
                                      ? Colors.cyanAccent
                                      : Colors.white,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                // Top-right 1 / N pill counter
                if (hasMultiple)
                  Positioned(
                    top: 12,
                    right: 12,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.6),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${safeIndex + 1} / ${images.length}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                // Bottom linked meaning caption pill (taps jump directly to definition)
                if (linkedSenseIdx != null &&
                    linkedSenseIdx < widget.senses.length)
                  Positioned(
                    left: 12,
                    right: 12,
                    bottom: 12,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: Material(
                        color: Colors.black.withOpacity(0.68),
                        borderRadius: BorderRadius.circular(999),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => widget.onJumpToSense(linkedSenseIdx),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.cyanAccent.withOpacity(0.22),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '#${linkedSenseIdx + 1}',
                                    style: const TextStyle(
                                      color: Colors.cyanAccent,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    widget.senses[linkedSenseIdx].de,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(
                                  Icons.arrow_downward_rounded,
                                  color: Colors.cyanAccent,
                                  size: 14,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // Left / Right navigation arrows for desktop/mouse convenience
                if (hasMultiple && safeIndex > 0)
                  Positioned(
                    left: 10,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: IconButton(
                        icon: const Icon(
                          Icons.chevron_left_rounded,
                          color: Colors.white,
                        ),
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withOpacity(0.45),
                        ),
                        onPressed: () {
                          _pageController.previousPage(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                          );
                        },
                      ),
                    ),
                  ),
                if (hasMultiple && safeIndex < images.length - 1)
                  Positioned(
                    right: 10,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: IconButton(
                        icon: const Icon(
                          Icons.chevron_right_rounded,
                          color: Colors.white,
                        ),
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black.withOpacity(0.45),
                        ),
                        onPressed: () {
                          _pageController.nextPage(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOut,
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (hasMultiple) ...[
          const SizedBox(height: 12),
          SizedBox(
            height: 64,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: images.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, idx) {
                final thumbUrl = images[idx];
                final isSelected = idx == safeIndex;
                final isThumbPreferred = widget.preferredUrl == thumbUrl;
                final int? thumbSenseIdx = widget.wordData.senseIndexForImage(
                  thumbUrl,
                  senseOverrides: widget.senseOverrides,
                );
                return GestureDetector(
                  onTap: () {
                    _pageController.animateToPage(
                      idx,
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOut,
                    );
                  },
                  child: Container(
                    width: 86,
                    height: 64,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? Colors.cyanAccent
                            : Colors.white.withOpacity(0.18),
                        width: isSelected ? 2.2 : 1,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          CachedMediaImage(
                            wordId: widget.wordId,
                            imageUrl: thumbUrl,
                            fit: BoxFit.cover,
                            onLoadFailed: () => _markFailed(thumbUrl),
                          ),
                          if (isThumbPreferred)
                            Positioned(
                              top: 2,
                              right: 2,
                              child: Container(
                                padding: const EdgeInsets.all(2),
                                decoration: const BoxDecoration(
                                  color: Colors.black54,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.star_rounded,
                                  color: Colors.amber,
                                  size: 11,
                                ),
                              ),
                            ),
                          if (thumbSenseIdx != null)
                            Positioned(
                              bottom: 2,
                              left: 2,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacity(0.72),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  '#${thumbSenseIdx + 1}',
                                  style: const TextStyle(
                                    color: Colors.cyanAccent,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _SenseImageGallery extends StatefulWidget {
  final int wordId;
  final List<String> images;
  final String? preferredUrl;
  final VoidCallback onPreferredChanged;
  final void Function(String imageUrl) onAttachToMeaning;

  const _SenseImageGallery({
    required this.wordId,
    required this.images,
    required this.preferredUrl,
    required this.onPreferredChanged,
    required this.onAttachToMeaning,
  });

  @override
  State<_SenseImageGallery> createState() => _SenseImageGalleryState();
}

class _SenseImageGalleryState extends State<_SenseImageGallery> {
  late PageController _pageController;
  final Set<String> _failedUrls = {};
  int _currentIndex = 0;

  List<String> get _visibleImages =>
      widget.images.where((u) => !_failedUrls.contains(u)).toList();

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
  }

  @override
  void didUpdateWidget(covariant _SenseImageGallery oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.wordId != widget.wordId) {
      _failedUrls.clear();
    }
    final vis = _visibleImages;
    if (_currentIndex >= vis.length) {
      _currentIndex = 0;
      if (_pageController.hasClients && vis.isNotEmpty) {
        _pageController.jumpToPage(0);
      }
    }
  }

  void _markFailed(String url) {
    if (!mounted) return;
    if (_failedUrls.add(url)) {
      setState(() {
        final remaining = _visibleImages.length;
        if (remaining > 0 && _currentIndex >= remaining) {
          _currentIndex = remaining - 1;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(_currentIndex);
          }
        }
      });
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final images = _visibleImages;
    if (images.isEmpty) return const SizedBox.shrink();
    final safeIndex = _currentIndex.clamp(0, images.length - 1);
    final hasMultiple = images.length >= 2;
    final currentUrl = images[safeIndex];
    final isPreferred = widget.preferredUrl == currentUrl;
    final double height = MediaQuery.of(context).size.width >= 600 ? 210 : 185;

    return SizedBox(
      height: height,
      width: double.infinity,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(color: Colors.black.withOpacity(0.18)),
            PageView.builder(
              controller: _pageController,
              itemCount: images.length,
              onPageChanged: (idx) => setState(() => _currentIndex = idx),
              itemBuilder: (_, idx) {
                final url = images[idx];
                return GestureDetector(
                  onTap: () =>
                      _openImageLightbox(context, widget.wordId, images, idx),
                  child: CachedMediaImage(
                    wordId: widget.wordId,
                    imageUrl: url,
                    width: double.infinity,
                    fit: BoxFit.contain,
                    onLoadFailed: () => _markFailed(url),
                    errorBuilder: (context, error, stackTrace) =>
                        const SizedBox.shrink(),
                  ),
                );
              },
            ),
            // Top-left Preferred Cover button
            Positioned(
              top: 8,
              left: 8,
              child: Tooltip(
                message: AppStrings.t(
                  'Set as cover image',
                  'Définir comme image principale',
                ),
                child: Material(
                  color: Colors.black.withOpacity(0.55),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () async {
                      await ProgressService().setPreferredImage(
                        widget.wordId,
                        currentUrl,
                      );
                      widget.onPreferredChanged();
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        isPreferred
                            ? Icons.star_rounded
                            : Icons.star_border_rounded,
                        color: isPreferred ? Colors.amber : Colors.white,
                        size: 16,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Top-right Attach to meaning + optional 1/N pill
            Positioned(
              top: 8,
              right: 8,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasMultiple) ...[
                    IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.6),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${safeIndex + 1}/${images.length}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Tooltip(
                    message: AppStrings.t(
                      'Attach to meaning',
                      'Associer à un sens',
                    ),
                    child: Material(
                      color: Colors.black.withOpacity(0.55),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => widget.onAttachToMeaning(currentUrl),
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(
                            Icons.link_rounded,
                            color: Colors.cyanAccent,
                            size: 16,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (hasMultiple && safeIndex > 0)
              Positioned(
                left: 6,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    icon: const Icon(
                      Icons.chevron_left_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.45),
                    ),
                    onPressed: () {
                      _pageController.previousPage(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                      );
                    },
                  ),
                ),
              ),
            if (hasMultiple && safeIndex < images.length - 1)
              Positioned(
                right: 6,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    icon: const Icon(
                      Icons.chevron_right_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black.withOpacity(0.45),
                    ),
                    onPressed: () {
                      _pageController.nextPage(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                      );
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SelectableImage extends StatefulWidget {
  final String imageUrl;
  final BoxFit fit;
  final int wordId;
  final VoidCallback onPreferredSelected;

  const SelectableImage({
    Key? key,
    required this.imageUrl,
    this.fit = BoxFit.contain,
    required this.wordId,
    required this.onPreferredSelected,
  }) : super(key: key);

  @override
  _SelectableImageState createState() => _SelectableImageState();
}

class _SelectableImageState extends State<SelectableImage> {
  bool _showOverlay = false;
  bool _loadFailed = false;

  @override
  void didUpdateWidget(covariant SelectableImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _loadFailed = false;
      _showOverlay = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loadFailed) return const SizedBox.shrink();
    return GestureDetector(
      onTap: () {
        setState(() {
          _showOverlay = !_showOverlay;
        });
      },
      child: Stack(
        alignment: Alignment.center,
        children: [
          CachedMediaImage(
            wordId: widget.wordId,
            imageUrl: widget.imageUrl,
            width: double.infinity,
            fit: widget.fit,
            onLoadFailed: () {
              if (mounted && !_loadFailed) {
                setState(() => _loadFailed = true);
              }
            },
            errorBuilder: (context, error, stackTrace) =>
                const SizedBox.shrink(),
          ),
          if (_showOverlay)
            Positioned.fill(
              child: Container(
                color: Colors.black.withOpacity(0.5),
                child: Center(
                  child: ElevatedButton.icon(
                    icon: Icon(Icons.star),
                    label: Text(AppStrings.t('Set as Preferred', 'Définir par défaut')),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber,
                      foregroundColor: Colors.black,
                    ),
                    onPressed: () async {
                      await ProgressService().setPreferredImage(
                        widget.wordId,
                        widget.imageUrl,
                      );
                      setState(() {
                        _showOverlay = false;
                      });
                      widget.onPreferredSelected();
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class CompareWithSection extends StatefulWidget {
  final List<WordComparison> comparisons;
  final String selfWord;
  final Map<String, int> learningWords;
  final void Function(int id, String text)? onWordTap;
  final Widget Function(String text, String id)? buildAudioButton;

  const CompareWithSection({
    Key? key,
    required this.comparisons,
    required this.selfWord,
    required this.learningWords,
    required this.onWordTap,
    this.buildAudioButton,
  }) : super(key: key);

  @override
  _CompareWithSectionState createState() => _CompareWithSectionState();
}

class _CompareWithSectionState extends State<CompareWithSection> {
  WordComparison? _selectedComparison;

  @override
  void initState() {
    super.initState();
    if (widget.comparisons.isNotEmpty) {
      _selectedComparison = widget.comparisons.first;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: 32),
        Center(
          child: Text(
            AppStrings.t('Compare with', 'Comparer avec'),
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
              color: Colors.purpleAccent.shade100,
            ),
          ),
        ),
        SizedBox(height: 16),
        Center(
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: widget.comparisons.map((comp) {
              final isSelected = _selectedComparison == comp;
              return GestureDetector(
                onTap: () {
                  setState(() {
                    _selectedComparison = comp;
                  });
                },
                child: Container(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? Colors.cyan
                        : Colors.black.withOpacity(0.3),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Text(
                    comp.word,
                    style: TextStyle(
                      color: isSelected ? Colors.white : Colors.white70,
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        if (_selectedComparison != null) ...[
          SizedBox(height: 24),
          Container(
            padding: EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.02),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: HighlightText(
                    text: _selectedComparison!.text,
                    selfWord: widget.selfWord,
                    learningWords: widget.learningWords,
                    onWordTap: widget.onWordTap,
                    normalStyle: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      height: 1.6,
                    ),
                  ),
                ),
                if (widget.buildAudioButton != null)
                  widget.buildAudioButton!(
                    _selectedComparison!.text,
                    'comp_${_selectedComparison!.text.hashCode}',
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class SlidingCardsView extends StatefulWidget {
  final int itemCount;
  final Widget Function(BuildContext context, int index) itemBuilder;
  final double viewportFraction;

  const SlidingCardsView({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.viewportFraction = 1.0,
  });

  @override
  State<SlidingCardsView> createState() => _SlidingCardsViewState();
}

class _SlidingCardsViewState extends State<SlidingCardsView> {
  late PageController _pageController;
  int _currentPage = 0;
  final Map<int, double> _heights = {};

  @override
  void initState() {
    super.initState();
    _pageController = PageController(
      viewportFraction: widget.itemCount <= 1 ? 1.0 : widget.viewportFraction,
    );
  }

  @override
  void didUpdateWidget(SlidingCardsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.itemCount != widget.itemCount ||
        oldWidget.viewportFraction != widget.viewportFraction) {
      _heights.clear();
      _currentPage = 0;
      _pageController.dispose();
      _pageController = PageController(
        viewportFraction: widget.itemCount <= 1 ? 1.0 : widget.viewportFraction,
      );
    }
  }

  void jumpToPage(int index) {
    if (widget.itemCount <= 1) return;
    final clamped = index.clamp(0, widget.itemCount - 1);
    setState(() => _currentPage = clamped);
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        clamped,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount == 0) return const SizedBox.shrink();
    if (widget.itemCount == 1) {
      return widget.itemBuilder(context, 0);
    }

    double maxHeight = _heights.values.fold(
      0.0,
      (prev, h) => h > prev ? h : prev,
    );
    if (maxHeight == 0) maxHeight = 280;

    return LayoutBuilder(
      builder: (context, constraints) {
        final cardWidth = constraints.maxWidth * widget.viewportFraction;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              children: [
                // Offstage measurement pass
                Offstage(
                  offstage: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(widget.itemCount, (index) {
                      return _MeasureSize(
                        onChange: (size) {
                          if (mounted &&
                              (_heights[index] ?? 0) != size.height) {
                            setState(() {
                              _heights[index] = size.height;
                            });
                          }
                        },
                        child: SizedBox(
                          width: cardWidth,
                          child: widget.itemBuilder(context, index),
                        ),
                      );
                    }),
                  ),
                ),
                // PageView
                SizedBox(
                  height: maxHeight,
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(
                      dragDevices: {
                        PointerDeviceKind.touch,
                        PointerDeviceKind.mouse,
                        PointerDeviceKind.trackpad,
                        PointerDeviceKind.stylus,
                      },
                    ),
                    child: PageView.builder(
                      controller: _pageController,
                      itemCount: widget.itemCount,
                      onPageChanged: (page) =>
                          setState(() => _currentPage = page),
                      itemBuilder: (context, index) {
                        return SizedBox(
                          width: cardWidth,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: SizedBox(
                              width: double.infinity,
                              child: widget.itemBuilder(context, index),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (_currentPage > 0)
                  IconButton(
                    icon: const Icon(
                      Icons.chevron_left,
                      size: 20,
                      color: Colors.white70,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    tooltip: AppStrings.t('Previous', 'Précédent'),
                    onPressed: () {
                      _pageController.previousPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeInOut,
                      );
                    },
                  )
                else
                  const SizedBox(width: 20),
                const SizedBox(width: 8),
                ...List.generate(widget.itemCount, (i) {
                  final isSelected = i == _currentPage;
                  return GestureDetector(
                    onTap: () {
                      _pageController.animateToPage(
                        i,
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeInOut,
                      );
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      width: isSelected ? 20 : 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: isSelected
                            ? Theme.of(context).colorScheme.primary
                            : Colors.white24,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  );
                }),
                const SizedBox(width: 8),
                if (_currentPage < widget.itemCount - 1)
                  IconButton(
                    icon: const Icon(
                      Icons.chevron_right,
                      size: 20,
                      color: Colors.white70,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    tooltip: AppStrings.t('Next', 'Suivant'),
                    onPressed: () {
                      _pageController.nextPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeInOut,
                      );
                    },
                  )
                else
                  const SizedBox(width: 20),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _MeasureSizeRenderObject extends RenderProxyBox {
  final ValueChanged<Size> onChange;
  Size? _oldSize;

  _MeasureSizeRenderObject(this.onChange);

  @override
  void performLayout() {
    super.performLayout();
    final newSize = child?.size ?? Size.zero;
    if (_oldSize != newSize) {
      _oldSize = newSize;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        onChange(newSize);
      });
    }
  }
}

class _MeasureSize extends SingleChildRenderObjectWidget {
  final ValueChanged<Size> onChange;

  const _MeasureSize({required this.onChange, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _MeasureSizeRenderObject(onChange);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _MeasureSizeRenderObject renderObject,
  ) {
    // Keep renderObject updated
  }
}

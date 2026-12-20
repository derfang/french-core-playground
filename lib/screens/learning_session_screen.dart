import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import '../services/progress_service.dart';
import '../services/settings_service.dart';
import '../services/database_service.dart';
import '../services/word_api_service.dart';
import '../l10n/app_strings.dart';
import '../models/word.dart';
import 'package:audioplayers/audioplayers.dart';
import 'word_view_screen.dart';
import '../services/review_question_service.dart';
import '../widgets/cached_media_image.dart';

enum SessionStep { view, test, finished }

class LearningSessionScreen extends StatefulWidget {
  const LearningSessionScreen({super.key});

  @override
  _LearningSessionScreenState createState() => _LearningSessionScreenState();
}

class _LearningSessionScreenState extends State<LearningSessionScreen> {
  final ProgressService _progressService = ProgressService();
  final ReviewQuestionService _reviewService = ReviewQuestionService();
  
  List<int> _queue = [];
  List<int> _recentViews = [];
  List<int> _testQueue = [];
  Set<int> _graduated = {};
  
  SessionStep _currentStep = SessionStep.view;
  int? _currentWordId;
  
  // Test State
  bool _isLoadingTest = false;
  DictWord? _currentDictWord;
  String _currentQuestionType = '';
  List<ReviewOption> _currentOptions = [];
  int? _selectedOptionId;
  bool? _wasCorrect;
  WordData? _currentWordData;
  dynamic _questionData;
  bool _showWordDetails = false;
  final AudioPlayer _audioPlayer = AudioPlayer();
  PreparedReviewQuestion? _activePreparedQuestion;
  int _audioSequenceId = 0;
  bool _isTransitioning = false;

  @override
  void initState() {
    super.initState();
    _queue = List<int>.from(_progressService.queuedWordsToLearn);
    if (_queue.length > 1) {
      final first = _queue.removeAt(0);
      _queue.shuffle();
      _queue.insert(0, first);
    }
    
    if (_queue.isEmpty) {
      _currentStep = SessionStep.finished;
    } else {
      _prefetchUpcomingWords();
      _nextAction();
    }
  }

  void _prefetchUpcomingWords() {
    final upcomingIds = <int>[];
    for (final id in _testQueue) {
      if (!upcomingIds.contains(id)) upcomingIds.add(id);
      if (upcomingIds.length >= 2) break;
    }
    if (upcomingIds.length < 2) {
      for (final id in _queue) {
        if (!upcomingIds.contains(id)) upcomingIds.add(id);
        if (upcomingIds.length >= 2) break;
      }
    }
    for (final id in upcomingIds) {
      _reviewService.getOrPrepareQuestionForWord(id, context: context);
    }
  }

  @override
  void dispose() {
    _stopAllAudio();
    _audioPlayer.dispose();
    super.dispose();
  }

  Future<void> _stopAllAudio() async {
    _audioSequenceId++;
    await _audioPlayer.stop();
  }

  void _nextAction() {
    if (_isTransitioning) return;
    _isTransitioning = true;

    _prefetchUpcomingWords();
    _stopAllAudio();
    _showWordDetails = false;

    if (_testQueue.isNotEmpty) {
      setState(() {
        _currentStep = SessionStep.test;
        _currentWordId = _testQueue.removeAt(0);
        _isLoadingTest = true;
        _selectedOptionId = null;
        _wasCorrect = null;
      });
      _generateQuestionFor(_currentWordId!);
    } else {
      if (_queue.isEmpty) {
        for (var id in _recentViews) {
          if (!_graduated.contains(id)) {
            _queue.add(id);
          }
        }
        _recentViews.clear();
      }
      
      if (_queue.isNotEmpty) {
        final newWord = _queue.removeAt(0);
        
        _recentViews.add(newWord);
        if (_recentViews.length > 4) {
          final oldest = _recentViews.removeAt(0);
          if (!_graduated.contains(oldest)) {
            _queue.add(oldest);
          }
        }
        
        _testQueue.clear();
        _testQueue.addAll(_recentViews);
        _testQueue.shuffle();
        
        setState(() {
          _currentStep = SessionStep.view;
          _currentWordId = newWord;
          _isTransitioning = false;
        });
      } else {
        setState(() {
          _currentStep = SessionStep.finished;
          _isTransitioning = false;
        });
      }
    }
  }

  Future<void> _generateQuestionFor(int wordId) async {
    final prepared = await _reviewService.getOrPrepareQuestionForWord(wordId, context: context);

    if (!mounted) {
      _isTransitioning = false;
      return;
    }

    if (prepared == null) {
      debugPrint('⚠️ [LearningSession] Skipping unpreparable word $wordId.');
      _recentViews.remove(wordId);
      _testQueue.remove(wordId);
      _isTransitioning = false;
      _nextAction();
      return;
    }

    // Rotate question variant so each appearance of this word challenges a different aspect
    if (prepared.variants.length > 1) {
      prepared.currentVariantIndex = (prepared.currentVariantIndex + 1) % prepared.variants.length;
    }
    final variant = prepared.currentVariant;

    // Dynamically regenerate and shuffle distractors and examples so questions never feel repetitive
    List<ReviewOption> options = List<ReviewOption>.from(variant.options);
    dynamic questionData = variant.questionData;

    if (variant.type == 'meaning' || variant.type == 'listening') {
      final targetMeaning = prepared.word.meaning.trim().isNotEmpty
          ? prepared.word.meaning.trim()
          : (prepared.wordData?.senses.isNotEmpty == true
                ? prepared.wordData!.senses.first.de.trim()
                : prepared.word.text);
      final freshDistractors = _reviewService
          .getRelevantDistractors(6, excludeId: wordId)
          .where((d) => d.meaning.trim().isNotEmpty)
          .take(3)
          .toList();
      if (freshDistractors.isNotEmpty) {
        options = [
          ReviewOption(prepared.word.id, targetMeaning, true),
          ...freshDistractors.map((d) => ReviewOption(d.id, d.meaning, false)),
        ];
      }
    } else if (variant.type == 'example' && prepared.wordData != null) {
      final sensesWithEx = prepared.wordData!.senses
          .where((s) => s.ex.trim().isNotEmpty)
          .toList();
      if (sensesWithEx.isNotEmpty) {
        sensesWithEx.shuffle();
        questionData = sensesWithEx.first.ex.trim();
      }
    } else if (variant.type == 'quote' && prepared.wordData != null && prepared.wordData!.quotes.isNotEmpty) {
      final quotes = prepared.wordData!.quotes.toList()..shuffle();
      questionData = quotes.first;
    }
    if (options.isEmpty) {
      options = [ReviewOption(prepared.word.id, prepared.word.meaning.isNotEmpty ? prepared.word.meaning : prepared.word.text, true)];
    }
    options.shuffle();

    setState(() {
      _activePreparedQuestion = prepared;
      _currentDictWord = prepared.word;
      _currentWordData = prepared.wordData;
      _currentQuestionType = variant.type;
      _currentOptions = options;
      _questionData = questionData;
      _isLoadingTest = false;
      _isTransitioning = false;
    });

    if (['meaning', 'listening', 'synonym', 'antonym', 'misspelling'].contains(_currentQuestionType)) {
      Future.delayed(const Duration(milliseconds: 300), () {
        if (!mounted) return;
        if (prepared.wordAudioPath != null && prepared.wordAudioPath!.isNotEmpty) {
          _playAudioPathDirectly(prepared.wordAudioPath!);
        } else {
          _playAudio(prepared.word.id.toString(), prepared.word.text);
        }
      });
    }
  }

  void _submitAnswer(int selectedId, bool isCorrect) async {
    if (_currentDictWord == null || _selectedOptionId != null) return;
    
    setState(() {
      _selectedOptionId = selectedId;
      _wasCorrect = isCorrect;
    });

    if (isCorrect) {
      _audioPlayer.play(AssetSource('sounds/success.mp3'));
      if (!_graduated.contains(_currentDictWord!.id)) {
        _graduated.add(_currentDictWord!.id);
        await _progressService.graduateWord(_currentDictWord!.id);
      }
    } else {
      _audioPlayer.play(AssetSource('sounds/fail.mp3'));
    }

    final targetWord = _currentDictWord!;
    if (_currentWordData == null || _currentWordData!.allImageUrls.isEmpty) {
      WordApiService.fetchWordData(targetWord.id.toString(), wordText: targetWord.text, isPrefetch: true).then((json) {
        if (!mounted || json.isEmpty || _currentDictWord?.id != targetWord.id) {
          return;
        }
        try {
          final refreshed = WordData.fromJson(targetWord.id, json);
          if (mounted && _currentDictWord?.id == targetWord.id) {
            setState(() {
              _currentWordData = refreshed;
            });
          }
        } catch (_) {}
      }).catchError((_) {});
    }

    await Future.delayed(Duration(milliseconds: 1200));

    if (mounted) {
      setState(() {
        _showWordDetails = true;
        _isTransitioning = false;
      });
      _playReviewAutoSequence();
    }
  }

  Future<void> _playAudioPathDirectly(String path) async {
    await _stopAllAudio();
    try {
      if (path.startsWith('http') || path.startsWith('data:')) {
        await _audioPlayer.play(UrlSource(path));
      } else {
        await _audioPlayer.play(DeviceFileSource(path));
      }
    } catch (_) {}
  }

  String _getCurrentExample() {
    if (_currentQuestionType == 'example' && _questionData is String) {
      return _questionData as String;
    }
    if (_activePreparedQuestion?.exampleText != null &&
        _activePreparedQuestion!.exampleText!.isNotEmpty) {
      return _activePreparedQuestion!.exampleText!;
    }
    if (_currentWordData != null) {
      final senses = _currentWordData!.senses.toList()..shuffle();
      for (final s in senses) {
        if (s.ex.trim().isNotEmpty) {
          return s.ex.trim();
        }
      }
    }
    return '';
  }

  Future<void> _playAudio(String wordId, String text) async {
    await _stopAllAudio();
    try {
      final path = await WordApiService.getAudioPath(
        wordId,
        wordText: text,
        isQuebec: SettingsService().preferQuebecAccent,
        useGoogleTts: false,
      );
      if (path.isNotEmpty) {
        if (path.startsWith('http') || path.startsWith('data:')) {
          await _audioPlayer.play(UrlSource(path));
        } else {
          await _audioPlayer.play(DeviceFileSource(path));
        }
      }
    } catch (_) {}
  }

  Future<void> _playReviewAutoSequence() async {
    final currentSeq = ++_audioSequenceId;
    final word = _currentDictWord;
    if (word == null) return;

    final activeQuestion = _activePreparedQuestion;

    final Future<String?> sentenceAudioFuture = () async {
      if (activeQuestion?.exampleAudioPath != null &&
          activeQuestion!.exampleAudioPath!.isNotEmpty) {
        return activeQuestion.exampleAudioPath;
      }
      if (activeQuestion?.exampleAudioFuture != null) {
        final res = await activeQuestion!.exampleAudioFuture;
        if (res != null && res.isNotEmpty) return res;
      }
      try {
        String example = _getCurrentExample();
        if (example.isEmpty && _currentWordData == null) {
          final json = await WordApiService.fetchWordData(
            word.id.toString(),
            wordText: word.text,
          );
          if (currentSeq != _audioSequenceId || !mounted) return null;
          final data = WordData.fromJson(word.id, json);
          for (final s in data.senses) {
            if (s.ex.trim().isNotEmpty) {
              example = s.ex.trim();
              break;
            }
          }
        }
        if (example.trim().isNotEmpty) {
          final sentenceText = 'Par exemple, $example';
          return await WordApiService.getSentenceAudioPath(
            sentenceText,
            isQuebec: SettingsService().preferQuebecAccent,
          );
        }
      } catch (_) {}
      return null;
    }();

    try {
      String wordAudioPath = activeQuestion?.wordAudioPath ?? '';
      if (wordAudioPath.isEmpty) {
        wordAudioPath = await WordApiService.getAudioPath(
          word.id.toString(),
          wordText: word.text,
          isQuebec: SettingsService().preferQuebecAccent,
          useGoogleTts: false,
        );
      }
      if (currentSeq != _audioSequenceId || !mounted) return;

      if (wordAudioPath.isNotEmpty) {
        if (wordAudioPath.startsWith('http') ||
            wordAudioPath.startsWith('data:')) {
          await _audioPlayer.play(UrlSource(wordAudioPath));
        } else {
          await _audioPlayer.play(DeviceFileSource(wordAudioPath));
        }

        final completer = Completer<void>();
        late final StreamSubscription sub;
        sub = _audioPlayer.onPlayerComplete.listen((_) {
          if (!completer.isCompleted) completer.complete();
        });

        await Future.any([
          completer.future,
          Future.delayed(const Duration(seconds: 5)),
        ]);
        await sub.cancel();
      }
    } catch (_) {}

    if (currentSeq != _audioSequenceId || !mounted) return;

    await Future.delayed(const Duration(milliseconds: 170));
    if (currentSeq != _audioSequenceId || !mounted) return;

    try {
      final exampleAudioPath = await sentenceAudioFuture;
      if (currentSeq != _audioSequenceId || !mounted) return;

      if (exampleAudioPath != null && exampleAudioPath.isNotEmpty) {
        if (exampleAudioPath.startsWith('http') ||
            exampleAudioPath.startsWith('data:')) {
          await _audioPlayer.play(UrlSource(exampleAudioPath));
        } else {
          await _audioPlayer.play(DeviceFileSource(exampleAudioPath));
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (_currentStep == SessionStep.finished) {
      return Scaffold(
        appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
        backgroundColor: Color(0xFF1E1B4B),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.celebration, color: Colors.amber, size: 80),
              SizedBox(height: 24),
              Text(AppStrings.t('Session Complete!', 'Session terminée !'), style: TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.bold)),
              SizedBox(height: 12),
              Text(AppStrings.t('All queued words processed.', 'Tous les mots ont été traités.'), style: TextStyle(color: Colors.white70, fontSize: 18)),
              SizedBox(height: 48),
              ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  padding: EdgeInsets.symmetric(horizontal: 40, vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                ),
                child: Text(AppStrings.t('Return Home', 'Retour à l\'accueil'), style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      );
    }

    if (_currentStep == SessionStep.view) {
      return WordViewScreen(
        key: ValueKey('view_'),
        wordId: _currentWordId!,
        bottomNavigationBarOverride: _buildContinueButton(),
      );
    }

    final theme = Theme.of(context);
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(kToolbarHeight + (defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0)),
        child: Padding(
          padding: EdgeInsets.only(top: defaultTargetPlatform == TargetPlatform.windows ? 16.0 : 0.0),
          child: AppBar(
            title: Text(AppStrings.t('Test', 'Test'), style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 2)),
            backgroundColor: Colors.transparent,
            elevation: 0,
          ),
        ),
      ),
      extendBodyBehindAppBar: true,
      body: Focus(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent) {
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              Navigator.maybePop(context);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.space) {
              if (_showWordDetails) {
                final dictWord = _currentDictWord;
                if (dictWord != null) {
                  _playAudio(dictWord.id.toString(), dictWord.text);
                }
              } else {
                if (['meaning', 'listening', 'synonym', 'antonym', 'misspelling'].contains(_currentQuestionType)) {
                  if (_activePreparedQuestion?.wordAudioPath != null && _activePreparedQuestion!.wordAudioPath!.isNotEmpty) {
                    _playAudioPathDirectly(_activePreparedQuestion!.wordAudioPath!);
                  } else if (_activePreparedQuestion != null) {
                    _playAudio(_activePreparedQuestion!.word.id.toString(), _activePreparedQuestion!.word.text);
                  }
                }
              }
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter) {
              if (_showWordDetails) {
                _nextAction();
                return KeyEventResult.handled;
              }
            }
            if (!_showWordDetails) {
              if (event.logicalKey == LogicalKeyboardKey.digit1 || event.logicalKey == LogicalKeyboardKey.numpad1) {
                if (_currentOptions.isNotEmpty && _selectedOptionId == null) _submitAnswer(_currentOptions[0].id, _currentOptions[0].isCorrect);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.digit2 || event.logicalKey == LogicalKeyboardKey.numpad2) {
                if (_currentOptions.length > 1 && _selectedOptionId == null) _submitAnswer(_currentOptions[1].id, _currentOptions[1].isCorrect);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.digit3 || event.logicalKey == LogicalKeyboardKey.numpad3) {
                if (_currentOptions.length > 2 && _selectedOptionId == null) _submitAnswer(_currentOptions[2].id, _currentOptions[2].isCorrect);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.digit4 || event.logicalKey == LogicalKeyboardKey.numpad4) {
                if (_currentOptions.length > 3 && _selectedOptionId == null) _submitAnswer(_currentOptions[3].id, _currentOptions[3].isCorrect);
                return KeyEventResult.handled;
              }
            }
          }
          return KeyEventResult.ignored;
        },
        child: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                theme.scaffoldBackgroundColor,
                Color(0xFF1E1B4B),
              ],
            ),
          ),
          child: SafeArea(
            child: _isLoadingTest 
                ? Center(child: CircularProgressIndicator(color: Colors.cyan))
                : _buildTestBody(),
          ),
        ),
      ),
    );
  }

  Widget _buildContinueButton() {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 800),
            child: Container(
              margin: EdgeInsets.fromLTRB(24, 0, 24, 24),
              child: ElevatedButton(
                onPressed: () {
                  _nextAction();
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.primary,
                  padding: EdgeInsets.symmetric(vertical: 20),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
              AppStrings.t('Got It - Start Testing', 'Compris - Commencer le test'),
              style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
            ),
                    SizedBox(width: 8),
                    Icon(Icons.arrow_forward, color: Colors.white),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  
  Future<void> _playExampleAudio(String exampleText) async {
    await _stopAllAudio();
    try {
      final path = await WordApiService.getSentenceAudioPath(
        exampleText,
        isQuebec: SettingsService().preferQuebecAccent,
      );
      if (path.isNotEmpty) {
        if (path.startsWith('http') || path.startsWith('data:')) {
          await _audioPlayer.play(UrlSource(path));
        } else {
          await _audioPlayer.play(DeviceFileSource(path));
        }
      }
    } catch (_) {}
  }

  
  void _shuffleQuestionType() {
    if (_activePreparedQuestion == null ||
        _activePreparedQuestion!.variants.length <= 1)
      return;

    final nextIndex =
        (_activePreparedQuestion!.currentVariantIndex + 1) %
        _activePreparedQuestion!.variants.length;
    _activePreparedQuestion!.currentVariantIndex = nextIndex;
    final variant = _activePreparedQuestion!.currentVariant;

    setState(() {
      _currentQuestionType = variant.type;
      _currentOptions = variant.options;
      _questionData = variant.questionData;
      _selectedOptionId = null;
      _wasCorrect = null;
    });

    if (variant.type == 'meaning' ||
        variant.type == 'listening' ||
        variant.type == 'synonym' ||
        variant.type == 'antonym' ||
        variant.type == 'misspelling') {
      if (_activePreparedQuestion?.wordAudioPath != null &&
          _activePreparedQuestion!.wordAudioPath!.isNotEmpty) {
        _playAudioPathDirectly(_activePreparedQuestion!.wordAudioPath!);
      } else {
        _playAudio(
          _activePreparedQuestion!.word.id.toString(),
          _activePreparedQuestion!.word.text,
        );
      }
    }
  }

  Widget _buildTestBody() {
    if (_currentDictWord == null) return Container();
    
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 600),
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: AnimatedSwitcher(
                  duration: Duration(milliseconds: 300),
                  transitionBuilder: (Widget child, Animation<double> animation) {
                    return FadeTransition(opacity: animation, child: child);
                  },
                  child: _showWordDetails
                      ? _buildWordDetailsOverlay('Continuing...')
                      : _buildQuestionArea(),
                ),
              ),
              if (_showWordDetails)
                Container(
                  margin: EdgeInsets.only(top: 20),
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _nextAction,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.cyan,
                      padding: EdgeInsets.symmetric(vertical: 18),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      elevation: 4,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
              AppStrings.t('Continue', 'Continuer'),
              style: TextStyle(color: Colors.black, fontSize: 18, fontWeight: FontWeight.bold),
            ),
                        SizedBox(width: 8),
                        Icon(Icons.arrow_forward_rounded, color: Colors.black),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuestionArea() {
    switch (_currentQuestionType) {
      case 'meaning':
        return _buildMeaningQuestion();
      case 'quote':
        return _buildQuoteQuestion();
      case 'example':
        return _buildExampleQuestion();
      case 'misspelling':
        return _buildMisspellingQuestion();
      case 'synonym':
        return _buildSynonymQuestion();
      case 'listening':
        return _buildListeningQuestion();
      case 'compare':
        return _buildCompareQuestion();
      case 'antonym':
        return _buildAntonymQuestion();
      default:
        return Center(
          child: Text(
            'Unknown question type',
            style: TextStyle(color: Colors.white),
          ),
        );
    }
  }

  double _getAdaptiveFontSize(String text) {
    final len = text.length;
    if (len <= 10) return 42;
    if (len <= 16) return 30;
    if (len <= 25) return 24;
    return 20;
  }

  double _getPassageFontSize(String text) {
    final len = text.length;
    if (len <= 100) return 19;
    if (len <= 200) return 17;
    return 15;
  }

  Widget _buildWordWithAudioPrompt() {
    final wordText = _currentDictWord!.text;
    final fontSize = _getAdaptiveFontSize(wordText);
    final isLongWord = !wordText.contains(' ') && wordText.length > 11;

    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Flexible(
          child: isLongWord
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    wordText,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: fontSize,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                )
              : Text(
                  wordText,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: fontSize,
                    fontWeight: FontWeight.bold,
                  ),
                ),
        ),
        SizedBox(width: 8),
        IconButton(
          icon: Icon(
            Icons.volume_up_rounded,
            color: Colors.cyanAccent,
            size: 28,
          ),
          onPressed: () => _playAudio(
            _currentDictWord!.id.toString(),
            _currentDictWord!.text,
          ),
          tooltip: AppStrings.t('Listen to pronunciation', 'Écouter la prononciation'),
        ),
      ],
    );
  }

  Widget _buildMeaningQuestion() {
    return _buildQuestionContainer(
      AppStrings.t('What is the meaning of...', 'Que signifie...'),
      _currentDictWord!.text,
      false,
      customMainWidget: _buildWordWithAudioPrompt(),
    );
  }

  Widget _buildQuoteQuestion() {
    if (_questionData is! WordQuote) {
      return _buildMeaningQuestion();
    }
    final quote = _questionData as WordQuote;
    final author = quote.authorName;

    final pattern = RegExp(
      RegExp.escape(_currentDictWord!.text),
      caseSensitive: false,
    );
    final maskedQuote = quote.text.replaceAll(pattern, '_______');

    return _buildQuestionContainer(
      AppStrings.t('Complete the quote by $author:', 'Complétez la citation de $author :'),
      '"$maskedQuote"',
      true,
      customMainWidget: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.format_quote_rounded,
            color: Colors.cyanAccent.withValues(alpha: 0.6),
            size: 36,
          ),
          SizedBox(height: 8),
          Text(
            '"$maskedQuote"',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white,
              fontSize: _getPassageFontSize(maskedQuote),
              fontStyle: FontStyle.italic,
              fontWeight: FontWeight.w500,
              height: 1.38,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMisspellingQuestion() {
    return _buildQuestionContainer(
      AppStrings.t('Listen and select the correct spelling', 'Écoutez et choisissez la bonne orthographe'),
      null,
      false,
      onTapPrompt: () =>
          _playAudio(_currentDictWord!.id.toString(), _currentDictWord!.text),
      customMainWidget: Center(
        child: Container(
          padding: EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.volume_up_rounded,
            size: 72,
            color: Colors.blueAccent,
          ),
        ),
      ),
    );
  }

  Widget _buildExampleQuestion() {
    if (_questionData is! String || (_questionData as String).trim().isEmpty) {
      return _buildMeaningQuestion();
    }
    final example = _questionData as String;

    final pattern = RegExp(
      RegExp.escape(_currentDictWord!.text),
      caseSensitive: false,
    );
    final maskedExample = example.replaceAll(pattern, '_______');

    return _buildQuestionContainer(
      AppStrings.t('Fill in the blank:', 'Complétez le mot manquant :'),
      '"$maskedExample"',
      true,
      customMainWidget: Text(
        '"$maskedExample"',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: Colors.white,
          fontSize: _getPassageFontSize(maskedExample),
          fontStyle: FontStyle.italic,
          fontWeight: FontWeight.w500,
          height: 1.38,
        ),
      ),
    );
  }

  Widget _buildSynonymQuestion() {
    return _buildQuestionContainer(
      AppStrings.t('Which word is a synonym for...', 'Quel mot est un synonyme de...'),
      _currentDictWord!.text,
      false,
      customMainWidget: _buildWordWithAudioPrompt(),
      customSubtitleWidget: Text.rich(
        TextSpan(
          text: 'Which word is a ',
          style: TextStyle(color: Colors.white70, fontSize: 18),
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                margin: EdgeInsets.symmetric(horizontal: 4),
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.cyanAccent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Colors.cyanAccent.withValues(alpha: 0.5),
                  ),
                ),
                child: Text(
                  'synonym',
                  style: TextStyle(
                    color: Colors.cyanAccent,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
            TextSpan(
              text: ' for...',
              style: TextStyle(color: Colors.white70, fontSize: 18),
            ),
          ],
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildAntonymQuestion() {
    return _buildQuestionContainer(
      AppStrings.t('Which word is an opposite (antonym) of...', 'Quel mot est un antonyme de...'),
      _currentDictWord!.text,
      false,
      customMainWidget: _buildWordWithAudioPrompt(),
      customSubtitleWidget: Text.rich(
        TextSpan(
          text: 'Which word is an ',
          style: TextStyle(color: Colors.white70, fontSize: 18),
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                margin: EdgeInsets.symmetric(horizontal: 4),
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.redAccent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.5),
                  ),
                ),
                child: Text(
                  'antonym (opposite)',
                  style: TextStyle(
                    color: Colors.redAccent.shade100,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
            TextSpan(
              text: ' of...',
              style: TextStyle(color: Colors.white70, fontSize: 18),
            ),
          ],
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildListeningQuestion() {
    return _buildQuestionContainer(
      AppStrings.t('Listen and select the meaning', 'Écoutez et choisissez la définition'),
      null,
      false,
      onTapPrompt: () =>
          _playAudio(_currentDictWord!.id.toString(), _currentDictWord!.text),
      customMainWidget: Center(
        child: Container(
          padding: EdgeInsets.all(32),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            shape: BoxShape.circle,
          ),
          child: Icon(
            Icons.volume_up_rounded,
            size: 72,
            color: Colors.blueAccent,
          ),
        ),
      ),
    );
  }

  Widget _buildCompareQuestion() {
    if (_questionData is! WordComparison) {
      return _buildMeaningQuestion();
    }
    final comp = _questionData as WordComparison;

    final pattern = RegExp(
      r'\b' + RegExp.escape(_currentDictWord!.text) + r'(s|es|ed|ing|d)?\b',
      caseSensitive: false,
    );
    final masked = comp.text.replaceAll(pattern, '_______');

    return _buildQuestionContainer(
      AppStrings.t('Fill in the blank for this comparison:', 'Complétez cette comparaison :'),
      masked,
      false,
      customMainWidget: Container(
        padding: EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white12),
        ),
        child: Text(
          masked,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: _getPassageFontSize(masked),
            height: 1.4,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildQuestionContainer(
    String subtitle,
    String? mainText,
    bool isItalic, {
    VoidCallback? onTapPrompt,
    Widget? customMainWidget,
    Widget? customSubtitleWidget,
  }) {
    final isPassage =
        (mainText != null && mainText.length > 35) || customMainWidget != null;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 800,
        ), // Slightly wider for long quotes
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Spacer(),
                  Expanded(
                    flex: 8,
                    child:
                        customSubtitleWidget ??
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.white70, fontSize: 18),
                        ),
                  ),
                  Expanded(
                    flex: 1,
                    child: IconButton(
                      icon: Icon(
                        Icons.shuffle,
                        color: Colors.white54,
                        size: 20,
                      ),
                      onPressed: _shuffleQuestionType,
                      tooltip: AppStrings.t('Change Question Type', 'Changer le type de question'),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 16),
              GestureDetector(
                onTap: onTapPrompt,
                child:
                    customMainWidget ??
                    Builder(
                      builder: (context) {
                        final text = mainText ?? '';
                        final isSingleLongWord =
                            !text.contains(' ') && text.length > 11;

                        if (isSingleLongWord) {
                          return FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              text,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: onTapPrompt != null
                                    ? Colors.blueAccent
                                    : Colors.white,
                                fontSize: _getAdaptiveFontSize(text),
                                fontWeight: FontWeight.bold,
                                fontStyle: isItalic
                                    ? FontStyle.italic
                                    : FontStyle.normal,
                              ),
                            ),
                          );
                        }

                        final passageFontSize = _getPassageFontSize(text);
                        return Text(
                          text,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: onTapPrompt != null
                                ? Colors.blueAccent
                                : Colors.white,
                            fontSize: passageFontSize,
                            fontWeight: isItalic
                                ? FontWeight.w600
                                : FontWeight.bold,
                            fontStyle: isItalic
                                ? FontStyle.italic
                                : FontStyle.normal,
                            height: 1.38,
                          ),
                        );
                      },
                    ),
              ),
              SizedBox(height: isPassage ? 20 : 36),
              ..._buildOptionsList(),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildOptionsList() {
    return _currentOptions.map((option) {
      Color bgColor = Colors.white.withOpacity(0.1);
      if (_selectedOptionId != null) {
        if (option.isCorrect) {
          bgColor = Colors.green;
        } else if (option.id == _selectedOptionId) {
          bgColor = Colors.red;
        } else {
          bgColor = Colors.white.withOpacity(0.05);
        }
      }

      return Padding(
        padding: const EdgeInsets.only(bottom: 12.0),
        child: ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: bgColor,
            foregroundColor: Colors.white,
            padding: EdgeInsets.symmetric(vertical: 20, horizontal: 24),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            alignment: Alignment.center,
          ),
          onPressed: () {
            if (_selectedOptionId == null) {
              _submitAnswer(option.id, option.isCorrect);
            }
          },
          child: Text(
            option.text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16),
          ),
        ),
      );
    }).toList();
  }

  Widget _buildWordDetailsOverlay(String nextStepText) {
    String example = _getCurrentExample();
    String meaning = _currentDictWord!.meaning;

    if (_currentWordData != null) {
      if (_currentWordData!.senses.isNotEmpty) {
        WordSense? matchingSense;
        if (example.isNotEmpty) {
          try {
            matchingSense = _currentWordData!.senses.firstWhere(
              (s) => s.ex.trim() == example,
            );
          } catch (_) {}
        }
        if (matchingSense == null) {
          final senses = _currentWordData!.senses.toList()..shuffle();
          matchingSense = senses.first;
        }
        meaning = matchingSense.de;
        if (example.isEmpty) {
          example = matchingSense.ex.trim();
        }
      }
    }

    final List<String> availableImages =
        _currentWordData?.allImageUrls ?? const [];

    String? preferredUrl = _progressService.getPreferredImage(
      _currentDictWord!.id,
    );
    String? displayImageUrl;
    if (availableImages.isNotEmpty) {
      if (preferredUrl != null && availableImages.contains(preferredUrl)) {
        displayImageUrl = preferredUrl;
      } else {
        displayImageUrl = availableImages.first;
      }
    }

    bool isMastered = nextStepText == 'Mastered!';
    final rank = DatabaseService.getWordRank(_currentDictWord!.id);

    final wordText = _currentDictWord!.text;
    final pos =
        (_currentWordData != null && _currentWordData!.senses.isNotEmpty)
        ? _currentWordData!.senses.first.ty
        : null;

    return Container(
      decoration: BoxDecoration(
        color: Color(0xFF1E1E1E), // Dark background for the card
        borderRadius: BorderRadius.circular(16),
        border: isMastered ? Border.all(color: Colors.amber, width: 2) : null,
        boxShadow: isMastered
            ? [
                BoxShadow(
                  color: Colors.amber.withValues(alpha: 0.3),
                  blurRadius: 20,
                  spreadRadius: 2,
                ),
              ]
            : null,
      ),
      padding: EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Dedicated full-width Word / Idiom title row with adaptive sizing
          Text(
            wordText,
            style: TextStyle(
              fontSize: wordText.length > 20
                  ? 22
                  : (wordText.length > 13 ? 26 : 30),
              fontWeight: FontWeight.bold,
              color: isMastered ? Colors.amber : Colors.white,
              height: 1.2,
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          SizedBox(height: 10),
          // 2. Unified metadata and actions bar
          Row(
            children: [
              if (rank != null) ...[
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.purpleAccent.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.purpleAccent.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    '#$rank',
                    style: TextStyle(
                      color: Colors.purpleAccent.shade100,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                SizedBox(width: 8),
              ],
              if (pos != null && pos.isNotEmpty) ...[
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.tealAccent.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: Colors.tealAccent.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    pos,
                    style: TextStyle(
                      color: Colors.tealAccent,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              Spacer(),
              IconButton(
                icon: Icon(
                  Icons.volume_up_rounded,
                  color: isMastered ? Colors.amber : Colors.cyanAccent,
                ),
                onPressed: () => _playAudio(
                  _currentDictWord!.id.toString(),
                  _currentDictWord!.text,
                ),
                tooltip: AppStrings.t('Listen to pronunciation', 'Écouter la prononciation'),
              ),
              IconButton(
                icon: Icon(Icons.open_in_new, color: Colors.white70),
                onPressed: () {
                  _stopAllAudio();
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => WordViewScreen(
                        wordId: _currentDictWord!.id,
                        wordText: _currentDictWord!.text,
                      ),
                    ),
                  );
                },
                tooltip: AppStrings.t('View Full Word Details', 'Voir la fiche complète'),
              ),
              PopupMenuButton<String>(
                icon: Icon(Icons.more_vert, color: Colors.white70),
                tooltip: AppStrings.t('Word Options', 'Options du mot'),
                onSelected: (value) async {
                  if (value == 'known') {
                    await ProgressService().markAsKnown(_currentDictWord!.id);
                    _nextAction();
                  } else if (value == 'learn') {
                    await ProgressService().markAsToLearn(
                      _currentDictWord!.id,
                    );
                    _nextAction();
                  } else if (value == 'override') {
                    final wordId = _currentDictWord!.id;
                    final initialStep = 0;
                    final newTreatedAsCorrect = !(_wasCorrect ?? false);

                    await _progressService.overrideReviewOutcome(
                      wordId,
                      initialStep,
                      newTreatedAsCorrect,
                    );

                    if (mounted) {
                      setState(() {
                        _wasCorrect = newTreatedAsCorrect;
                      });

                      final isNowMastered = _progressService.knownWordIds
                          .contains(wordId);
                      final currentProg = _progressService.getProgress(
                        wordId,
                      );
                      final stepNum = isNowMastered
                          ? 12
                          : (currentProg?.rememberCount ?? 1);

                      final String msg = newTreatedAsCorrect
                          ? (isNowMastered
                                ? AppStrings.t('Result inverted: Mastered!', 'Résultat inversé : Maîtrisé !')
                                : AppStrings.t('Result inverted: Advanced to Step $stepNum', 'Résultat inversé : Étape $stepNum'))
                          : (stepNum == 1
                                ? AppStrings.t('Result inverted: Reset to Step 1', 'Résultat inversé : Étape 1')
                                : AppStrings.t('Result inverted: Moved back to Step $stepNum', 'Résultat inversé : Étape $stepNum'));

                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Row(
                            children: [
                              Icon(
                                newTreatedAsCorrect
                                    ? Icons.check_circle_rounded
                                    : Icons.replay_rounded,
                                color: Colors.white,
                                size: 20,
                              ),
                              SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  msg,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          backgroundColor: newTreatedAsCorrect
                              ? Colors.green.shade800
                              : Colors.indigo.shade800,
                          behavior: SnackBarBehavior.floating,
                          duration: Duration(seconds: 2),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      );
                    }
                  }
                },
                itemBuilder: (context) {
                  final wasCorrect = _wasCorrect ?? false;
                  final isResetMode =
                      SettingsService().reviewMistakePenalty != 'oneStep';
                  return [
                    PopupMenuItem(
                      value: 'override',
                      child: Row(
                        children: [
                          Icon(
                            wasCorrect
                                ? Icons.arrow_downward_rounded
                                : Icons.arrow_upward_rounded,
                            color: wasCorrect
                                ? Colors.orangeAccent
                                : Colors.greenAccent,
                            size: 20,
                          ),
                          SizedBox(width: 8),
                          Text(
                            wasCorrect
                                ? (isResetMode
                                      ? AppStrings.t('Treat as Incorrect (Reset to Step 1)', 'Compter comme faux (Étape 1)')
                                      : AppStrings.t('Treat as Incorrect (Previous Step)', 'Compter comme faux (-1 étape)'))
                                : AppStrings.t('Treat as Correct (Next Step)', 'Compter comme juste (+1 étape)'),
                          ),
                        ],
                      ),
                    ),
                    PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'known',
                      child: Row(
                        children: [
                          Icon(
                            Icons.done_all_rounded,
                            color: Colors.cyanAccent,
                            size: 20,
                          ),
                          SizedBox(width: 8),
                          Text(AppStrings.t('Mark as Known', 'Marquer comme connu')),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'learn',
                      child: Row(
                        children: [
                          Icon(
                            Icons.bookmark_outline_rounded,
                            color: Colors.amberAccent,
                            size: 20,
                          ),
                          SizedBox(width: 8),
                          Text(AppStrings.t('Move to should learn', 'Déplacer vers À apprendre')),
                        ],
                      ),
                    ),
                  ];
                },
              ),
            ],
          ),
          SizedBox(height: 20),
          Text(
            meaning,
            style: TextStyle(
              fontSize: 18,
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (example.isNotEmpty) ...[
            SizedBox(height: 16),
            Container(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      example,
                      style: TextStyle(
                        fontSize: 16,
                        fontStyle: FontStyle.italic,
                        color: Colors.white70,
                      ),
                    ),
                  ),
                  SizedBox(width: 8),
                  IconButton(
                    icon: Icon(
                      Icons.volume_up_rounded,
                      color: Colors.cyanAccent.shade100,
                      size: 22,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: BoxConstraints(),
                    onPressed: () => _playExampleAudio(example),
                    tooltip: AppStrings.t('Listen to example', 'Écouter l\'exemple'),
                  ),
                ],
              ),
            ),
          ],
          if (displayImageUrl != null) ...[
            SizedBox(height: 16),
            Expanded(
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: CachedMediaImage(
                      key: ValueKey('${_currentDictWord!.id}_$displayImageUrl'),
                      wordId: _currentDictWord!.id,
                      imageUrl: displayImageUrl,
                      width: double.infinity,
                      height: double.infinity,
                      fit: BoxFit.contain,
                    ),
                  ),
                  if (availableImages.length > 1)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          icon: Icon(Icons.refresh, color: Colors.white),
                          tooltip: AppStrings.t('Change Picture', 'Changer d\'image'),
                          onPressed: () async {
                            int currentIdx = availableImages.indexOf(
                              displayImageUrl!,
                            );
                            int nextIdx =
                                (currentIdx + 1) % availableImages.length;
                            await _progressService.setPreferredImage(
                              _currentDictWord!.id,
                              availableImages[nextIdx],
                            );
                            if (mounted) setState(() {});
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ] else ...[
            SizedBox(height: 16),
            Expanded(
              child: Container(
                padding: EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.03),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.06),
                  ),
                ),
                child:
                    _currentWordData != null &&
                        _currentWordData!.senses.length > 1
                    ? ListView(
                        padding: EdgeInsets.zero,
                        children: [
                          Text(
                            AppStrings.t('OTHER DEFINITIONS', 'AUTRES DÉFINITIONS'),
                            style: TextStyle(
                              color: Colors.white38,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1,
                            ),
                          ),
                          SizedBox(height: 8),
                          for (
                            int sIdx = 1;
                            sIdx < _currentWordData!.senses.length;
                            sIdx++
                          ) ...[
                            Container(
                              margin: EdgeInsets.only(bottom: 8),
                              padding: EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.04),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${sIdx + 1}. ${_currentWordData!.senses[sIdx].de}',
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  if (_currentWordData!
                                      .senses[sIdx]
                                      .ex
                                      .isNotEmpty) ...[
                                    SizedBox(height: 4),
                                    Text(
                                      'â€œ${_currentWordData!.senses[sIdx].ex}â€',
                                      style: TextStyle(
                                        color: Colors.white38,
                                        fontSize: 12,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ],
                      )
                    : Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.auto_stories_rounded,
                              size: 40,
                              color: Colors.white24,
                            ),
                            SizedBox(height: 8),
                            Text(
                              AppStrings.t(
                                'No illustration in dictionary',
                                'Aucune illustration dans le dictionnaire',
                              ),
                              style: TextStyle(
                                color: Colors.white38,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

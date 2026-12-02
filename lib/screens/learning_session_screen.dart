import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import '../models/word.dart';
import '../services/database_service.dart';
import '../services/progress_service.dart';
import '../services/review_question_service.dart';
import '../services/settings_service.dart';
import '../services/word_api_service.dart';
import '../widgets/french_accent_bar.dart';
import 'word_view_screen.dart';

enum SessionStep { view, test, finished }

/// Interleaved 4-word sliding-window active recall session.
class LearningSessionScreen extends StatefulWidget {
  const LearningSessionScreen({super.key});

  @override
  State<LearningSessionScreen> createState() => _LearningSessionScreenState();
}

class _LearningSessionScreenState extends State<LearningSessionScreen> {
  final ProgressService _progressService = ProgressService();
  final ReviewQuestionService _reviewService = ReviewQuestionService();
  final AudioPlayer _audioPlayer = AudioPlayer();
  final TextEditingController _spellingCtrl = TextEditingController();

  List<int> _queue = [];
  final List<int> _recentViews = [];
  final List<int> _testQueue = [];
  final Set<int> _graduated = {};

  SessionStep _currentStep = SessionStep.view;
  int? _currentWordId;

  bool _isLoadingTest = false;
  DictWord? _currentDictWord;
  String _currentQuestionType = '';
  List<ReviewOption> _currentOptions = [];
  dynamic _questionData;
  int? _selectedOptionId;
  bool? _wasCorrect;
  PreparedReviewQuestion? _activePrepared;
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

  @override
  void dispose() {
    _audioPlayer.dispose();
    _spellingCtrl.dispose();
    super.dispose();
  }

  void _prefetchUpcomingWords() {
    final ids = <int>[..._testQueue.take(2), ..._queue.take(2)];
    for (final id in ids.toSet().take(3)) {
      _reviewService.getOrPrepareQuestionForWord(id, context: context);
    }
  }

  void _nextAction() {
    if (_isTransitioning) return;
    _isTransitioning = true;
    _prefetchUpcomingWords();

    if (_testQueue.isNotEmpty) {
      setState(() {
        _currentStep = SessionStep.test;
        _currentWordId = _testQueue.removeAt(0);
        _isLoadingTest = true;
        _selectedOptionId = null;
        _wasCorrect = null;
        _spellingCtrl.clear();
      });
      _generateQuestionFor(_currentWordId!);
    } else {
      if (_queue.isEmpty) {
        for (final id in _recentViews) {
          if (!_graduated.contains(id)) _queue.add(id);
        }
        _recentViews.clear();
      }

      if (_queue.isNotEmpty) {
        final newWord = _queue.removeAt(0);
        _recentViews.add(newWord);
        if (_recentViews.length > 4) {
          final oldest = _recentViews.removeAt(0);
          if (!_graduated.contains(oldest)) _queue.add(oldest);
        }
        _testQueue
          ..clear()
          ..addAll(_recentViews)
          ..shuffle();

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
        _playSfx('sounds/finish.mp3');
      }
    }
  }

  Future<void> _generateQuestionFor(int wordId) async {
    final prepared = await _reviewService.getOrPrepareQuestionForWord(
      wordId,
      context: context,
    );
    if (!mounted) {
      _isTransitioning = false;
      return;
    }
    if (prepared == null) {
      _graduated.add(wordId);
      _isTransitioning = false;
      _nextAction();
      return;
    }
    setState(() {
      _activePrepared = prepared;
      _currentDictWord = prepared.word;
      final variant = prepared.currentVariant;
      _currentQuestionType = variant.type;
      _currentOptions = variant.options;
      _questionData = variant.questionData;
      _isLoadingTest = false;
      _isTransitioning = false;
    });
  }

  Future<void> _playSfx(String assetPath) async {
    try {
      await _audioPlayer.play(AssetSource(assetPath));
    } catch (_) {}
  }

  Future<void> _playWordAudio() async {
    final q = _activePrepared;
    if (q == null) return;
    try {
      final path = q.wordAudioPath ??
          await WordApiService.getAudioPath(
            q.word.id.toString(),
            wordText: q.word.text,
            isQuebec: SettingsService().preferQuebecAccent,
          );
      if (path.isNotEmpty) {
        await _audioPlayer.play(
          path.startsWith('data:') ? UrlSource(path) : DeviceFileSource(path),
        );
      }
    } catch (_) {}
  }

  Future<void> _answerOption(ReviewOption opt) async {
    if (_wasCorrect != null || _currentWordId == null) return;
    final ok = opt.isCorrect;
    setState(() {
      _selectedOptionId = opt.id;
      _wasCorrect = ok;
    });
    await _playSfx(ok ? 'sounds/correct.wav' : 'sounds/wrong.wav');
    if (ok) {
      _graduated.add(_currentWordId!);
      await _progressService.graduateWord(_currentWordId!);
    } else {
      _queue.add(_currentWordId!);
    }
  }

  Future<void> _submitSpelling() async {
    if (_wasCorrect != null ||
        _currentWordId == null ||
        _currentDictWord == null) {
      return;
    }
    final guess = _spellingCtrl.text.trim().toLowerCase().replaceAll('’', "'");
    if (guess.isEmpty) return;
    final ok = guess == _currentDictWord!.text.trim().toLowerCase();
    setState(() {
      _wasCorrect = ok;
      _selectedOptionId = ok ? _currentWordId : -99;
    });
    await _playSfx(ok ? 'sounds/correct.wav' : 'sounds/wrong.wav');
    if (ok) {
      _graduated.add(_currentWordId!);
      await _progressService.graduateWord(_currentWordId!);
    } else {
      _queue.add(_currentWordId!);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_currentStep == SessionStep.finished) {
      return Scaffold(
        appBar: AppBar(title: const Text('Session d’apprentissage')),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.celebration_rounded, size: 76, color: Colors.amber),
              const SizedBox(height: 16),
              Text(
                'Bravo ! ${_graduated.length} mot(s) appris.',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Retour à l’accueil'),
              ),
            ],
          ),
        ),
      );
    }

    if (_currentStep == SessionStep.view && _currentWordId != null) {
      final w = DatabaseService.getWordById(_currentWordId!);
      return WordViewScreen(
        key: ValueKey('learn_view_$_currentWordId'),
        wordId: _currentWordId!,
        wordText: w?.text,
        bottomNavigationBarOverride: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                OutlinedButton(
                  onPressed: () async {
                    final id = _currentWordId!;
                    _graduated.add(id);
                    await _progressService.markAsKnown(id);
                    _nextAction();
                  },
                  child: const Text('Déjà connu'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _nextAction,
                    icon: const Icon(Icons.arrow_forward_rounded),
                    label: const Text('Continuer'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Rappel actif')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _isLoadingTest || _currentDictWord == null
              ? const CircularProgressIndicator()
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Chip(
                                    label: Text(_currentQuestionType.toUpperCase()),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.volume_up_rounded),
                                    onPressed: _playWordAudio,
                                  ),
                                ],
                              ),
                              if (_currentQuestionType != 'listening' &&
                                  _currentQuestionType != 'spelling' &&
                                  _currentQuestionType != 'misspelling' &&
                                  _currentQuestionType != 'quote' &&
                                  _currentQuestionType != 'example')
                                Text(
                                  '${_currentDictWord!.text} ${_currentDictWord!.badge}',
                                  style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              if (_questionData != null) ...[
                                const SizedBox(height: 10),
                                Text(
                                  _questionData is WordQuote
                                      ? '« ${ReviewQuestionService.maskTargetInFrenchSentence((_questionData as WordQuote).text, _currentDictWord!.text)} »'
                                      : (_currentQuestionType == 'example'
                                          ? ReviewQuestionService.maskTargetInFrenchSentence(
                                              _questionData.toString(),
                                              _currentDictWord!.text,
                                            )
                                          : _questionData.toString()),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(fontSize: 16),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (_currentQuestionType == 'spelling') ...[
                        TextField(
                          controller: _spellingCtrl,
                          enabled: _wasCorrect == null,
                          textAlign: TextAlign.center,
                          decoration: InputDecoration(
                            hintText: 'Tapez le mot en français…',
                            filled: true,
                            fillColor: Colors.white.withValues(alpha: 0.06),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onSubmitted: (_) => _submitSpelling(),
                        ),
                        const SizedBox(height: 10),
                        if (_wasCorrect == null) ...[
                          FrenchAccentBar(controller: _spellingCtrl),
                          const SizedBox(height: 10),
                          ElevatedButton(
                            onPressed: _submitSpelling,
                            child: const Text('Vérifier'),
                          ),
                        ],
                      ] else
                        ..._currentOptions.map(
                          (opt) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: ListTile(
                              tileColor: _wasCorrect == null
                                  ? Colors.white.withValues(alpha: 0.05)
                                  : (opt.isCorrect
                                      ? Colors.green.withValues(alpha: 0.25)
                                      : (opt.id == _selectedOptionId
                                          ? Colors.red.withValues(alpha: 0.25)
                                          : Colors.white.withValues(alpha: 0.05))),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              title: Text(opt.text),
                              onTap: _wasCorrect == null
                                  ? () => _answerOption(opt)
                                  : null,
                            ),
                          ),
                        ),
                      if (_wasCorrect != null) ...[
                        const SizedBox(height: 14),
                        ElevatedButton.icon(
                          onPressed: _nextAction,
                          icon: const Icon(Icons.arrow_forward_rounded),
                          label: Text(
                            _wasCorrect!
                                ? 'Continuer (${_currentDictWord!.text})'
                                : 'Réviser plus tard (${_currentDictWord!.text})',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

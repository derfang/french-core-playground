import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/word.dart';
import '../services/database_service.dart';
import '../services/progress_service.dart';
import '../services/review_question_service.dart';
import '../services/settings_service.dart';
import '../services/word_api_service.dart';
import '../widgets/cached_media_image.dart';
import '../widgets/french_accent_bar.dart';
import 'word_view_screen.dart';

class ReviewScreen extends StatefulWidget {
  const ReviewScreen({super.key});

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  final ProgressService _progressService = ProgressService();
  final ReviewQuestionService _reviewService = ReviewQuestionService();
  final AudioPlayer _audioPlayer = AudioPlayer();
  final TextEditingController _spellingCtrl = TextEditingController();
  final FocusNode _keyboardFocus = FocusNode();

  List<WordProgress> _dueWords = [];
  int _currentIndex = 0;
  DictWord? _currentDictWord;
  WordData? _currentWordData;
  String _currentQuestionType = '';
  List<ReviewOption> _currentOptions = [];
  dynamic _questionData;
  int? _selectedOptionId;
  bool? _wasCorrect;
  int? _initialRememberCount;
  bool _showWordDetails = false;
  bool _isLoading = true;
  bool _isTransitioning = false;
  PreparedReviewQuestion? _activePreparedQuestion;

  @override
  void initState() {
    super.initState();
    _initReviewSession();
  }

  @override
  void dispose() {
    _reviewService.deleteExampleAudio(_currentIndex);
    _reviewService.endReviewSession();
    _audioPlayer.dispose();
    _spellingCtrl.dispose();
    _keyboardFocus.dispose();
    super.dispose();
  }

  void _initReviewSession() {
    _reviewService.startReviewSession(context: context);
    _dueWords = List<WordProgress>.from(_reviewService.currentSessionQueue);
    _currentIndex = 0;

    final cachedFirst = _reviewService.getCachedQuestion(0);
    if (cachedFirst != null) {
      _applyQuestion(cachedFirst);
      _isLoading = false;
      _warmUpUpcoming(0);
    } else {
      _isLoading = true;
      _loadNextWord();
    }
  }

  void _warmUpUpcoming(int currentIndex) {
    for (int offset = 1; offset <= 3; offset++) {
      final nextIdx = currentIndex + offset;
      if (nextIdx < _dueWords.length) {
        _reviewService.getOrPrepareQuestion(nextIdx, context: context);
      }
    }
  }

  void _applyQuestion(PreparedReviewQuestion question) {
    _activePreparedQuestion = question;
    final variant = question.currentVariant;

    _currentDictWord = question.word;
    _currentWordData = question.wordData;
    _currentQuestionType = variant.type;
    _currentOptions = variant.options;
    _questionData = variant.questionData;
    _selectedOptionId = null;
    _wasCorrect = null;
    _spellingCtrl.clear();
    _initialRememberCount =
        _progressService.getProgress(question.word.id)?.rememberCount ?? 0;
    _showWordDetails = false;

    if (variant.type == 'meaning' ||
        variant.type == 'listening' ||
        variant.type == 'synonym' ||
        variant.type == 'antonym' ||
        variant.type == 'misspelling' ||
        variant.type == 'spelling') {
      Future.delayed(const Duration(milliseconds: 250), () {
        if (!mounted) return;
        _playCurrentWordAudio();
      });
    }
  }

  Future<void> _loadNextWord() async {
    if (_currentIndex >= _dueWords.length) {
      setState(() {
        _isLoading = false;
        _isTransitioning = false;
        _currentDictWord = null;
      });
      _playSfx('sounds/finish.mp3');
      return;
    }

    final prepared = await _reviewService.getOrPrepareQuestion(
      _currentIndex,
      context: context,
    );

    if (!mounted) {
      _isTransitioning = false;
      return;
    }

    if (prepared == null) {
      _currentIndex++;
      await _loadNextWord();
      return;
    }

    setState(() {
      _applyQuestion(prepared);
      _isLoading = false;
      _isTransitioning = false;
    });
    _warmUpUpcoming(_currentIndex);
  }

  void _shuffleQuestionType() {
    if (_activePreparedQuestion == null ||
        _activePreparedQuestion!.variants.length <= 1) {
      return;
    }
    final nextIdx = (_activePreparedQuestion!.currentVariantIndex + 1) %
        _activePreparedQuestion!.variants.length;
    _activePreparedQuestion!.currentVariantIndex = nextIdx;
    setState(() {
      _applyQuestion(_activePreparedQuestion!);
    });
  }

  Future<void> _playSfx(String assetPath) async {
    try {
      await _audioPlayer.play(AssetSource(assetPath));
    } catch (_) {}
  }

  Future<void> _playCurrentWordAudio() async {
    final q = _activePreparedQuestion;
    if (q == null) return;
    try {
      if (q.wordAudioPath != null && q.wordAudioPath!.isNotEmpty) {
        if (q.wordAudioPath!.startsWith('data:')) {
          await _audioPlayer.play(UrlSource(q.wordAudioPath!));
        } else {
          await _audioPlayer.play(DeviceFileSource(q.wordAudioPath!));
        }
      } else {
        final path = await WordApiService.getAudioPath(
          q.word.id.toString(),
          wordText: q.word.text,
          isQuebec: SettingsService().preferQuebecAccent,
        );
        if (path.isNotEmpty) {
          await _audioPlayer.play(
            path.startsWith('data:')
                ? UrlSource(path)
                : DeviceFileSource(path),
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _selectOption(ReviewOption opt) async {
    if (_wasCorrect != null || _currentDictWord == null) return;
    final correct = opt.isCorrect;
    setState(() {
      _selectedOptionId = opt.id;
      _wasCorrect = correct;
    });
    await _progressService.recordReview(_currentDictWord!.id, correct);
    await _playSfx(correct ? 'sounds/correct.wav' : 'sounds/wrong.wav');
  }

  Future<void> _submitSpelling() async {
    if (_wasCorrect != null || _currentDictWord == null) return;
    final guess = _spellingCtrl.text.trim().toLowerCase().replaceAll('’', "'");
    final target = _currentDictWord!.text.trim().toLowerCase();
    if (guess.isEmpty) return;

    final correct = guess == target;
    setState(() {
      _wasCorrect = correct;
      _selectedOptionId = correct ? _currentDictWord!.id : -99;
    });
    await _progressService.recordReview(_currentDictWord!.id, correct);
    await _playSfx(correct ? 'sounds/correct.wav' : 'sounds/wrong.wav');
  }

  Future<void> _overrideOutcome(bool markCorrect) async {
    if (_currentDictWord == null || _initialRememberCount == null) return;
    await _progressService.overrideReviewOutcome(
      _currentDictWord!.id,
      _initialRememberCount!,
      markCorrect,
    );
    setState(() {
      _wasCorrect = markCorrect;
    });
  }

  void _advance() {
    if (_isTransitioning) return;
    _isTransitioning = true;
    _reviewService.deleteExampleAudio(_currentIndex);
    setState(() {
      _currentIndex++;
      _isLoading = true;
    });
    _loadNextWord();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return KeyboardListener(
      focusNode: _keyboardFocus,
      autofocus: _currentQuestionType != 'spelling',
      onKeyEvent: (event) {
        if (event is! KeyDownEvent || _currentQuestionType == 'spelling') return;
        if (_wasCorrect == null) {
          final keys = [
            LogicalKeyboardKey.digit1,
            LogicalKeyboardKey.digit2,
            LogicalKeyboardKey.digit3,
            LogicalKeyboardKey.digit4,
          ];
          final idx = keys.indexOf(event.logicalKey);
          if (idx >= 0 && idx < _currentOptions.length) {
            _selectOption(_currentOptions[idx]);
          }
        } else if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.space) {
          _advance();
        }
      },
      child: Scaffold(
        appBar: PreferredSize(
          preferredSize: Size.fromHeight(
            kToolbarHeight +
                (defaultTargetPlatform == TargetPlatform.windows ? 12.0 : 0.0),
          ),
          child: Padding(
            padding: EdgeInsets.only(
              top: defaultTargetPlatform == TargetPlatform.windows ? 12.0 : 0.0,
            ),
            child: AppBar(
              title: Text(
                _dueWords.isEmpty
                    ? 'Révision'
                    : 'Révision (${(_currentIndex + 1).clamp(1, _dueWords.length)}/${_dueWords.length})',
              ),
              actions: [
                if (_activePreparedQuestion != null &&
                    _activePreparedQuestion!.variants.length > 1 &&
                    _wasCorrect == null)
                  IconButton(
                    icon: const Icon(Icons.shuffle_rounded),
                    tooltip: 'Changer le type de question',
                    onPressed: _shuffleQuestionType,
                  ),
              ],
            ),
          ),
        ),
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [theme.scaffoldBackgroundColor, const Color(0xFF1E1B4B)],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: _isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : _currentDictWord == null
                        ? _buildCompletedState()
                        : _buildQuestionBody(theme),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompletedState() {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.emoji_events_rounded, size: 80, color: Colors.amber),
          const SizedBox(height: 16),
          const Text(
            'Session terminée !',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          const Text(
            'Tous les mots dus ont été révisés.',
            style: TextStyle(color: Colors.white70),
          ),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Retour à l’accueil'),
          ),
        ],
      ),
    );
  }

  Widget _buildQuestionBody(ThemeData theme) {
    final word = _currentDictWord!;
    final showWordTitle = _currentQuestionType == 'meaning' ||
        _currentQuestionType == 'synonym' ||
        _currentQuestionType == 'antonym';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildPromptCard(word, showWordTitle),
          const SizedBox(height: 18),
          if (_currentQuestionType == 'spelling')
            _buildSpellingInput(word)
          else
            ...List.generate(_currentOptions.length, (i) {
              return _buildOptionTile(_currentOptions[i], i + 1);
            }),
          if (_wasCorrect != null) ...[
            const SizedBox(height: 16),
            _buildFeedbackBar(word),
          ],
          if (_showWordDetails && _currentWordData != null) ...[
            const SizedBox(height: 16),
            _buildDetailsPreview(word, _currentWordData!),
          ],
        ],
      ),
    );
  }

  Widget _buildPromptCard(DictWord word, bool showWordTitle) {
    String subtitle = '';
    String badgeLabel = '';

    switch (_currentQuestionType) {
      case 'meaning':
        badgeLabel = 'DÉFINITION';
        break;
      case 'listening':
        badgeLabel = 'ÉCOUTE';
        subtitle = 'Écoutez la prononciation et choisissez le sens.';
        break;
      case 'spelling':
        badgeLabel = 'ORTHOGRAPHE';
        subtitle = _questionData?.toString() ?? word.meaning;
        break;
      case 'quote':
        badgeLabel = 'CITATION';
        final q = _questionData as WordQuote?;
        if (q != null) {
          final masked =
              ReviewQuestionService.maskTargetInFrenchSentence(q.text, word.text);
          subtitle = '« $masked »\n— ${q.authorName}';
        }
        break;
      case 'example':
        badgeLabel = 'CONTEXTE';
        final ex = _questionData?.toString() ?? '';
        subtitle =
            ReviewQuestionService.maskTargetInFrenchSentence(ex, word.text);
        break;
      case 'synonym':
        badgeLabel = 'SYNONYMES';
        subtitle = 'Choisissez les synonymes correspondants.';
        break;
      case 'antonym':
        badgeLabel = 'ANTONYMES';
        subtitle = 'Choisissez les contraires correspondants.';
        break;
      case 'misspelling':
        badgeLabel = 'PIÈGE & HOMOPHONE';
        subtitle = 'Choisissez la bonne orthographe pour : « ${word.meaning} »';
        break;
      case 'compare':
        badgeLabel = 'NUANCE';
        final comp = _questionData as WordComparison?;
        if (comp != null) {
          subtitle = ReviewQuestionService.maskTargetInFrenchSentence(
            comp.text,
            word.text,
          );
        }
        break;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Chip(
                  label: Text(
                    badgeLabel,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.volume_up_rounded),
                  onPressed: _playCurrentWordAudio,
                ),
              ],
            ),
            if (_activePreparedQuestion?.displayImageUrl != null &&
                _wasCorrect != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: CachedMediaImage(
                    wordId: word.id,
                    imageUrl: _activePreparedQuestion!.displayImageUrl!,
                    height: 150,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
              ),
            if (showWordTitle) ...[
              Text(
                word.text,
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              if (word.badge.isNotEmpty || word.ipa.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${word.badge}  ${word.ipa.isNotEmpty ? '/${word.ipa}/' : ''}',
                    style: const TextStyle(color: Colors.white60),
                  ),
                ),
            ],
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 16, height: 1.45),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSpellingInput(DictWord word) {
    return Column(
      children: [
        TextField(
          controller: _spellingCtrl,
          enabled: _wasCorrect == null,
          autofocus: true,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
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
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: _submitSpelling,
            icon: const Icon(Icons.check_rounded),
            label: const Text('Vérifier'),
          ),
        ] else
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Réponse : ${word.text} ${word.badge}',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: _wasCorrect! ? Colors.greenAccent : Colors.redAccent,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildOptionTile(ReviewOption opt, int indexNumber) {
    Color? borderColor;
    Color? bgColor;
    if (_wasCorrect != null) {
      if (opt.isCorrect) {
        borderColor = Colors.greenAccent;
        bgColor = Colors.green.withValues(alpha: 0.2);
      } else if (opt.id == _selectedOptionId) {
        borderColor = Colors.redAccent;
        bgColor = Colors.red.withValues(alpha: 0.2);
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: _wasCorrect == null ? () => _selectOption(opt) : null,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: bgColor ?? Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: borderColor ?? Colors.white.withValues(alpha: 0.12),
              width: borderColor != null ? 1.8 : 1,
            ),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: Colors.white.withValues(alpha: 0.1),
                child: Text(
                  '$indexNumber',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  opt.text,
                  style: const TextStyle(fontSize: 15, height: 1.35),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFeedbackBar(DictWord word) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: (_wasCorrect! ? Colors.green : Colors.red).withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (_wasCorrect! ? Colors.greenAccent : Colors.redAccent)
              .withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(
                _wasCorrect! ? Icons.check_circle : Icons.cancel,
                color: _wasCorrect! ? Colors.greenAccent : Colors.redAccent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _wasCorrect!
                      ? 'Bravo ! ${word.text} (${word.badge})'
                      : 'Correct : ${word.text} (${word.badge})',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              TextButton(
                onPressed: () => _overrideOutcome(!_wasCorrect!),
                child: Text(_wasCorrect! ? 'Marquer faux' : 'Marquer juste'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: () {
                  setState(() => _showWordDetails = !_showWordDetails);
                },
                icon: const Icon(Icons.info_outline, size: 18),
                label: Text(_showWordDetails ? 'Masquer' : 'Détails'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          WordViewScreen(wordId: word.id, wordText: word.text),
                    ),
                  );
                },
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Fiche'),
              ),
              const Spacer(),
              ElevatedButton.icon(
                onPressed: _advance,
                icon: const Icon(Icons.arrow_forward_rounded),
                label: const Text('Suivant'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDetailsPreview(DictWord word, WordData data) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${word.text}  ${word.badge}  ${word.ipa.isNotEmpty ? '/${word.ipa}/' : ''}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 8),
            for (final s in data.senses.take(2)) ...[
              Text('• ${s.de}', style: const TextStyle(color: Colors.white)),
              if (s.ex.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 10, top: 2, bottom: 6),
                  child: Text(
                    '« ${s.ex} »',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

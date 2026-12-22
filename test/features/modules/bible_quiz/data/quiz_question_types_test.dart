import 'package:flutter_test/flutter_test.dart';
import 'package:church_on_app/features/modules/bible_quiz/data/bible_quiz_service.dart';

/// Question-type parsing: the quiz mixes DB rows, the seed bank and AI
/// batches, each with a different shape. Every one of these used to be a
/// runtime crash or a silently wrong type.
void main() {
  group('QuizQuestion.fromMap', () {
    test('reads `question_type` and numeric correct_answers', () {
      final q = QuizQuestion.fromMap({
        'id': 'q1',
        'question': 'Which are fruits of the Spirit?',
        'options': ['Love', 'Anger', 'Joy', 'Fear'],
        'question_type': 'all_that_apply',
        'correct_answers': [0, 2],
        'difficulty': 'Medium',
        'category': 'NT',
        'points': 20,
      });
      expect(q.isMultipleAnswer, isTrue);
      expect(q.correctAnswers, [0, 2]);
      expect(q.correctAnswer, 0);
      expect(q.points, 20);
    });

    test('accepts string / letter answer arrays and JSON-encoded arrays', () {
      final letters = QuizQuestion.fromMap({
        'question': 'Pick two',
        'options': ['A1', 'B1', 'C1'],
        'correct_answers': ['A', 'C'],
      });
      expect(letters.correctAnswers, [0, 2]);

      final jsonString = QuizQuestion.fromMap({
        'question': 'Pick two',
        'options': ['A1', 'B1', 'C1'],
        'correct_answers': '[1,2]',
      });
      expect(jsonString.correctAnswers, [1, 2]);
    });

    test('never throws on non-string options or odd points', () {
      final q = QuizQuestion.fromMap({
        'question': 'Numbers as options?',
        'options': [1, 2, 3],
        'correct_answer': 1,
        'points': '15',
      });
      expect(q.options, ['1', '2', '3']);
      expect(q.correctAnswer, 1);
      expect(q.points, 15);
      expect(q.isMultipleAnswer, isFalse);
    });

    test('more than one correct answer makes it multi-answer', () {
      final q = QuizQuestion.fromMap({
        'question': 'Two right answers',
        'options': ['a', 'b', 'c'],
        'correct_answers': [0, 1],
      });
      expect(q.isMultipleAnswer, isTrue);
    });
  });
}

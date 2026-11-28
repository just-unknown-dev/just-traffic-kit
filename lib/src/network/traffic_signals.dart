import 'traffic_path.dart' show TurnKind;

/// What a light shows a road.
enum SignalState {
  /// Go (giving way where the turn must).
  green,

  /// Stop if you safely can.
  amber,

  /// Stop.
  red,
}

/// One phase of a junction's lights: the turns each approach may take
/// ([moves]: approach index to bits, `1 << TurnKind.index`), green for
/// [green] seconds.
final class SignalPhase {
  /// A phase letting [moves] go for [green] seconds.
  SignalPhase(this.moves, {this.green = 12});

  /// Every turn of each of [approaches], for [green] seconds.
  SignalPhase.approaches(Iterable<int> approaches, {this.green = 12}) : moves = {for (final a in approaches) a: SignalPhase.allTurns};

  /// Approach index to the turns ([bit]) it may take.
  final Map<int, int> moves;

  /// Its green, seconds.
  final double green;

  /// The bit of a turn of [kind] in [moves].
  static int bit(TurnKind kind) => 1 << kind.index;

  /// Every turn.
  static const int allTurns = 15;
}

/// A junction's lights: phases of turns let go together, each green, then
/// amber, then red all round for a moment, in turn. A turn green in one
/// phase and the next stays green across the change.
final class TrafficSignals {
  /// Lights cycling through [phases].
  TrafficSignals(this.phases, {this.amber = 3, this.allRed = 1.5, double offset = 0}) : time = 0 {
    var t = 0.0;
    for (final p in phases) {
      _starts.add(t);
      t += p.green + amber + allRed;
    }
    cycle = t;
    time = _wrap(offset);
  }

  /// Phases of whole approaches ([approaches], each a list of approach
  /// indices), every turn of each, each [green] seconds.
  factory TrafficSignals.ofApproaches(List<List<int>> approaches, {double green = 12, double amber = 3, double allRed = 1.5, double offset = 0}) =>
      TrafficSignals([for (final p in approaches) SignalPhase.approaches(p, green: green)], amber: amber, allRed: allRed, offset: offset);

  /// The phases, in turn.
  final List<SignalPhase> phases;

  /// Each phase's amber and all-red, seconds.
  final double amber, allRed;

  final List<double> _starts = [];

  /// The whole cycle's length, seconds.
  late final double cycle;

  /// Seconds into the cycle.
  double time;

  double _wrap(double t) {
    final c = cycle;
    if (c <= 0) return 0;
    final w = t % c;
    return w < 0 ? w + c : w;
  }

  /// Moves its time on by [dt] seconds.
  void advance(double dt) => time = _wrap(time + dt);

  /// The phase showing now.
  int get phase {
    for (var i = phases.length - 1; i > 0; i--) {
      if (time >= _starts[i]) return i;
    }
    return 0;
  }

  /// Seconds into the phase showing now.
  double get phaseTime => phases.isEmpty ? 0 : time - _starts[phase];

  /// When phase [i] starts, seconds into the cycle.
  double startOf(int i) => _starts[i];

  /// What approach [approach] is shown now for a turn of [turn]; with no
  /// turn, the best any of its turns is shown (its main lamps).
  SignalState stateOf(int approach, {TurnKind? turn}) {
    if (phases.isEmpty) return SignalState.green;
    final p = phase;
    final mask = phases[p].moves[approach] ?? 0;
    if (turn != null) return _state(approach, p, mask & SignalPhase.bit(turn));
    var best = SignalState.red;
    for (var k = 0; k < 4; k++) {
      final b = mask & (1 << k);
      if (b == 0) continue;
      final s = _state(approach, p, b);
      if (s.index < best.index) best = s;
    }
    return best;
  }

  /// The state now of [approach]'s turns [bits], let go in phase [p].
  SignalState _state(int approach, int p, int bits) {
    if (bits == 0) return SignalState.red;
    final t = time - _starts[p];
    if (t < phases[p].green) return SignalState.green;
    // Green in the next phase too: no amber between.
    if (phases.length > 1) {
      final next = phases[(p + 1) % phases.length].moves[approach] ?? 0;
      if (next & bits == bits) return SignalState.green;
    }
    if (t < phases[p].green + amber) return SignalState.amber;
    return SignalState.red;
  }

  /// Seconds until approach [approach] next turns green for a turn of
  /// [turn] (any of its turns, with none): 0 while green.
  double untilGreen(int approach, {TurnKind? turn}) {
    if (phases.isEmpty) return 0;
    if (stateOf(approach, turn: turn) == SignalState.green) return 0;
    final want = turn == null ? SignalPhase.allTurns : SignalPhase.bit(turn);
    final now = phase;
    for (var k = 1; k <= phases.length; k++) {
      final p = (now + k) % phases.length;
      if ((phases[p].moves[approach] ?? 0) & want != 0) {
        var dt = _starts[p] - time;
        if (dt <= 0) dt += cycle;
        return dt;
      }
    }
    return double.infinity;
  }
}

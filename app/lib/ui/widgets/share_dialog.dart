import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:silky_scroll/silky_scroll.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../domain/feed_item.dart';
import '../spoken.dart';

Future<void> showShareDialog(BuildContext context, VideoItem item, {Duration position = Duration.zero}) {
  return showDialog<void>(
    context: context,
    builder: (_) => ShareDialog(item: item, position: position),
  );
}

/// The same dialog for a whole playlist: its page's address, and nothing to
/// start at.
Future<void> showPlaylistShareDialog(BuildContext context, {required String playlistId, required String title}) {
  return showDialog<void>(
    context: context,
    builder: (_) => ShareDialog.playlist(playlistId: playlistId, title: title),
  );
}

const Set<String> _launchableSchemes = {'http', 'https', 'mailto'};

void _openInBrowser(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !_launchableSchemes.contains(uri.scheme)) return;
  unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
}

/// The share sheet (mock 4) + OS shows the system sharesheet.
///
/// Drawn **disabled**: we need `IDataTransferManagerInterop::ShowShareUIForWindow(HWND)`
/// WinRT interop through the runner.
class ShareDialog extends StatefulWidget {
  /// The short form for a video, because it is the one that survives being
  /// pasted into a chat client that eats query strings — and `?t=` is the only
  /// parameter anything here appends.
  ShareDialog({super.key, required VideoItem item, required this.position})
    : title = item.title,
      link = 'https://youtu.be/${item.id}',
      embedSrc = 'https://www.youtube.com/embed/${item.id}',
      subject = 'video';

  const ShareDialog.playlist({super.key, required String playlistId, required this.title})
    : link = 'https://www.youtube.com/playlist?list=$playlistId',
      embedSrc = 'https://www.youtube.com/embed/videoseries?list=$playlistId',
      subject = 'playlist',
      position = Duration.zero;

  final String title;

  /// The address that is shared, before any "Start at".
  final String link;

  /// The `src` of the embed code's frame.
  final String embedSrc;

  /// "video" or "playlist", for the one sentence that names it.
  final String subject;

  /// Where the video was when the dialog opened. `Duration.zero` when this is
  /// not the video that is playing, which is what hides "Start at".
  final Duration position;

  @override
  State<ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<ShareDialog> {
  bool _startAt = false;

  /// The Copy button is showing its check.
  bool _copied = false;
  Timer? _copiedReset;

  /// How long the check stays, and how long it takes to come and go.
  static const Duration _copiedFor = Duration(milliseconds: 1800);
  static const Duration _copiedMotion = Duration(milliseconds: 240);

  @override
  void dispose() {
    _copiedReset?.cancel();
    super.dispose();
  }

  // "Start at" is only ever offered for a video, whose addresses carry no query.
  String get _link => _startAt ? '${widget.link}?t=${widget.position.inSeconds}' : widget.link;

  String get _embed {
    final start = _startAt ? '?start=${widget.position.inSeconds}' : '';
    return '<iframe width="560" height="315" '
        'src="${widget.embedSrc}$start" '
        'title="${htmlEscape.convert(widget.title)}" frameborder="0" allowfullscreen></iframe>';
  }

  /// The check shows at the press, not when the clipboard answers: the write is
  /// a platform round trip, and a button that reacts a beat late reads as a
  /// missed click.
  void _copyLink() {
    _copiedReset?.cancel();
    setState(() => _copied = true);
    _copiedReset = Timer(_copiedFor, () {
      if (mounted) setState(() => _copied = false);
    });
    unawaited(_copy(_link, 'Link copied'));
  }

  Future<void> _copy(String value, String said) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(said)));
  }

  // ignore: rill_lints/no_color_literals
  final faceBookColor = const Color(0xFF0866FF);
  // ignore: rill_lints/no_color_literals
  final xColor = const Color(0xFF000000);
  // ignore: rill_lints/no_color_literals
  final redditColor = const Color(0xFFFF4500);
  // ignore: rill_lints/no_color_literals
  final messagesColor = const Color(0xFFFFFFFF);
  // ignore: rill_lints/no_color_literals
  final telegramColor = const Color(0xFF0088CC);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = widget.title;

    // Six targets at 56 + 12 of gutter fit the 460 the dialog is wide, so there
    // is no scroll and therefore no chevron. Mock 4 has one because YouTube's
    // row genuinely runs off the edge; drawing the affordance over content that
    // never moves would be worse than not drawing it.
    final targets = <Widget>[
      _ShareTarget(
        label: 'Embed',
        spoken: 'Copy embed code',
        icon: Icons.code,
        onTap: () => _copy(_embed, 'Embed code copied'),
      ),
      _ShareTarget(
        label: 'X',
        hoverColor: xColor,
        iconBuilder: (color, _) => SizedBox(
          width: 21,
          height: 21,
          child: SvgPicture.asset(
            'assets/icons/x.svg',
            colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          ),
        ),
        onTap: () => _openInBrowser(
          'https://x.com/intent/post'
          '?url=${Uri.encodeComponent(_link)}&text=${Uri.encodeComponent(title)}',
        ),
      ),
      _ShareTarget(
        label: 'Reddit',
        hoverColor: redditColor,
        iconBuilder: (color, isHovered) => SizedBox(
          width: 31,
          height: 31,
          child: SvgPicture.asset(
            'assets/icons/reddit.svg',
          ),
        ),
        onTap: () => _openInBrowser(
          'https://www.reddit.com/submit'
          '?url=${Uri.encodeComponent(_link)}&title=${Uri.encodeComponent(title)}',
        ),
      ),
      _ShareTarget(
        label: 'Facebook',
        hoverColor: faceBookColor,
        iconBuilder: (color, _) => SizedBox(
          width: 48,
          height: 48,
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Transform.scale(
              scale: 1.35,
              child: SvgPicture.asset(
                'assets/icons/facebook.svg',
                colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
              ),
            ),
          ),
        ),
        onTap: () => _openInBrowser(
          'https://www.facebook.com/sharer/sharer.php?u=${Uri.encodeComponent(_link)}',
        ),
      ),
      _ShareTarget(
        label: 'Messages',
        hoverColor: messagesColor,
        iconBuilder: (color, isHovered) => SizedBox(
          width: 48,
          height: 48,
          child: Padding(
            padding: const EdgeInsets.all(10).copyWith(top: 13),
            child: SvgPicture.asset(
              'assets/icons/messages.svg',
            ),
          ),
        ),
        onTap: () => _openInBrowser(
          'https://messages.google.com/web/welcome?redirectUrl=${Uri.encodeComponent("/share?text=${Uri.encodeComponent(_link)}")}',
        ),
      ),
      _ShareTarget(
        label: 'Telegram',
        hoverColor: telegramColor,
        iconBuilder: (color, _) => SizedBox(
          width: 40,
          height: 40,
          child: SvgPicture.asset(
            'assets/icons/telegram.svg',
            colorFilter: ColorFilter.mode(color, BlendMode.srcIn),
          ),
        ),
        onTap: () => _openInBrowser(
          'https://t.me/share/url'
          '?url=${Uri.encodeComponent(_link)}&text=${Uri.encodeComponent(title)}',
        ),
      ),
      _ShareTarget(
        label: 'Email',
        spoken: 'Send by email',
        icon: Icons.mail_outline,
        onTap: () => _openInBrowser(
          'mailto:?subject=${Uri.encodeComponent(title)}&body=${Uri.encodeComponent(_link)}',
        ),
      ),
    ];

    // The dialog's name when it opens; without it Narrator read the first text it found.
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      label: 'Share',
      explicitChildNodes: true,
      child: Dialog(
        backgroundColor: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: SizedBox(
          width: 460,
          child: Padding(
            // The gutters live on each section rather than on the whole column:
            // the close button has to sit closer to the edge than the content
            // does, and a single outer padding cannot give it that.
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: 24, right: 12),
                  child: Row(
                    children: [
                      const SizedBox(width: 36),
                      Expanded(
                        child: Text(
                          'Share',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: scheme.onSurface),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, size: 20),
                        tooltip: 'Close',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                // Not wired yet, so not narrated at all: nothing to do with it and a
                // sentence that promises it.
                ExcludeSemantics(
                  child: Column(
                    children: [
                      FilledButton.icon(
                        onPressed: null,
                        icon: const Icon(Icons.share, size: 18),
                        label: const Text('Share via Windows…'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 40),
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Share this ${widget.subject} using the OS share sheet.',
                        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: ExcludeSemantics(
                    child: Text(
                      // Not "Share" a second time: the title already said it, and
                      // the label's job here is to separate the row that works from
                      // the button above it that does not yet.
                      'Send to',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: SizedBox(
                    height: 70,
                    child: SilkyListView.builder(
                      shrinkWrap: true,
                      itemCount: targets.length,
                      scrollDirection: Axis.horizontal,
                      itemBuilder: (context, index) => Padding(
                        padding: EdgeInsets.only(right: index == targets.length - 1 ? 0 : 6),
                        child: targets[index],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Container(
                    height: 44,
                    padding: const EdgeInsets.only(left: 16, right: 4.5),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          // The address is for the eyes; the button beside it says what it does.
                          child: ExcludeSemantics(
                            child: Tooltip(
                              message: _link,
                              margin: const EdgeInsets.only(left: 64),
                              preferBelow: true,
                              verticalOffset: 30,
                              waitDuration: const Duration(milliseconds: 500),
                              child: Text(
                                _link,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 13, color: scheme.onSurface),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // The one white thing in the dialog, same as the mock and
                        // the same role the pills go to when they are on.
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4.5),
                          child: FilledButton(
                            onPressed: _copyLink,
                            style: FilledButton.styleFrom(
                              backgroundColor: scheme.inverseSurface,
                              foregroundColor: scheme.onInverseSurface,
                              minimumSize: const Size(0, 32),
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                            ),
                            // The name goes in the button: around it, the dialog got it.
                            child: Semantics(
                              label: 'Copy link',
                              child: ExcludeSemantics(
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Transform.translate(offset: const Offset(0, -1), child: const Text('Copy')),
                                    // The check makes its own room as it pops in: the button
                                    // is against the right edge, so the word moves left. Not
                                    // clipped; at no width its scale is 0 and nothing is drawn.
                                    AnimatedAlign(
                                      duration: _copiedMotion,
                                      curve: Curves.easeOutCubic,
                                      alignment: Alignment.centerLeft,
                                      widthFactor: _copied ? 1 : 0,
                                      child: Padding(
                                        padding: const EdgeInsets.only(left: 6),
                                        child: AnimatedScale(
                                          duration: _copiedMotion,
                                          curve: _copied ? Curves.easeOutBack : Curves.easeInOutCubicEmphasized,
                                          scale: _copied ? 1 : 0,
                                          child: const Icon(Icons.check_rounded, size: 18),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Nothing to start at on a video that has not started, and nothing
                // to offer when the thing being shared is not the thing playing.
                if (widget.position > Duration.zero) ...[
                  const SizedBox(height: 10),
                  // The row is the checkbox, to Tab to and to hear; the box in it is for the eyes and the mouse.
                  Semantics(
                    container: true,
                    checked: _startAt,
                    label: 'Start at ${spokenDuration(widget.position)}',
                    child: InkWell(
                      borderRadius: BorderRadius.only(bottomLeft: Radius.circular(8), bottomRight: Radius.circular(8)),
                      onTap: () => setState(() => _startAt = !_startAt),
                      child: ExcludeSemantics(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                          child: Row(
                            children: [
                              ExcludeFocus(
                                child: Checkbox(
                                  value: _startAt,
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  onChanged: (next) => setState(() => _startAt = next ?? false),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text('Start at', style: TextStyle(fontSize: 13, color: scheme.onSurface)),
                              const SizedBox(width: 8),
                              Text(
                                _formatDuration(widget.position),
                                style: TextStyle(fontSize: 13, color: scheme.primary),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 16),
                ],
              ],
            ),
          ),
        ),
        ),
    );
  }
}

String _formatDuration(Duration d) {
  final hours = d.inHours;
  final minutes = d.inMinutes.remainder(60).toString().padLeft(hours > 0 ? 2 : 1, '0');
  final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
}

class _ShareTarget extends StatefulWidget {
  const _ShareTarget({
    required this.label,
    this.spoken,
    this.icon,
    this.iconBuilder,
    this.hoverColor,
    required this.onTap,
  });

  final String label;

  /// What a screen reader says, where it is not "Send to" and the label: "X" alone says nothing.
  final String? spoken;
  final IconData? icon;
  final Widget Function(Color color, bool isHovered)? iconBuilder;
  final Color? hoverColor;
  final VoidCallback onTap;

  @override
  State<_ShareTarget> createState() => _ShareTargetState();
}

class _ShareTargetState extends State<_ShareTarget> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isHoverState = _isHovered && widget.hoverColor != null;
    final bg = isHoverState ? widget.hoverColor! : scheme.surfaceContainerHighest;
    // ignore: rill_lints/no_color_literals
    final iconColor = isHoverState ? const Color(0xFFFFFFFF) : scheme.onSurface;

    return SizedBox(
      width: 60,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: bg,
            ),
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              // The name is given once, on the button; the glyph and the caption below it
              // are pictures of it.
              child: Semantics(
                container: true,
                button: true,
                label: widget.spoken ?? 'Send to ${widget.label}',
                child: InkWell(
                  customBorder: const CircleBorder(), // the focus ring is a circle too
                  onHover: (hovered) => setState(() => _isHovered = hovered),
                  onTap: widget.onTap,
                  child: ExcludeSemantics(
                    child: SizedBox(
                      width: 48,
                      height: 48,
                      child: Center(
                        child: widget.icon != null
                            ? Icon(widget.icon, size: 22, color: iconColor)
                            : widget.iconBuilder != null
                            ? widget.iconBuilder!(iconColor, _isHovered)
                            : Text(
                                widget.label,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: iconColor,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          ExcludeSemantics(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

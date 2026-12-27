import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// How a channel's Posts tab lays its posts out: one whole post under the other, as YouTube
/// does, or cards in columns. Chosen on the tab itself and kept between runs.
enum PostsView {
  list,
  grid;

  static PostsView fromStored(String? value) => value == grid.name ? grid : list;
}

const String postsViewKey = 'channel_posts_view';

class PostsViewController extends Notifier<PostsView> {
  PostsViewController({this.initial = PostsView.list});

  final PostsView initial;

  @override
  PostsView build() => initial;

  Future<void> set(PostsView view) async {
    if (state == view) return;
    state = view;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(postsViewKey, view.name);
    } catch (_) {
      // A preference that did not stick still applied for this run.
    }
  }
}

final postsViewProvider = NotifierProvider<PostsViewController, PostsView>(PostsViewController.new);

/// The stored value, for seeding [postsViewProvider] before `runApp`.
Future<PostsView> readPostsView() async {
  final prefs = await SharedPreferences.getInstance();
  return PostsView.fromStored(prefs.getString(postsViewKey));
}

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/collection_cubit.dart';
import '../../shared/widgets.dart';
import 'feed_pages.dart';

/// POST-4E (D-P17 a): the member's saved posts, newest saved first. Private to
/// them. Read from the server every time (never from a cache): posts they can
/// no longer see are simply not in the list.
class SavedPostsPage extends StatelessWidget {
  const SavedPostsPage({super.key});
  @override
  Widget build(BuildContext c) => BlocProvider(
    create: (d) => CollectionCubit(repository(d), 'posts/bookmarks')..load(),
    child: const _SavedPosts(),
  );
}

class _SavedPosts extends StatelessWidget {
  const _SavedPosts();
  @override
  Widget build(BuildContext c) => BlocBuilder<CollectionCubit, CollectionState>(
    builder: (d, s) {
      final cubit = d.read<CollectionCubit>();
      return RefreshIndicator(
        onRefresh: () => cubit.load(),
        child: ListView(
          padding: const EdgeInsets.all(16),
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            const PageHeading('Saved posts', 'Only you can see what you save.'),
            if (s.loading && s.items.isEmpty) ...const [
              FeedSkeleton(),
              FeedSkeleton(),
            ] else if (s.items.isEmpty && s.error != null)
              ErrorPanel(s.error!, retry: () => cubit.load())
            else if (s.items.isEmpty && s.loaded && s.cursor == null)
              const BrandEmptyState(
                asset: 'empty-feed',
                title: 'No saved posts yet.',
                message: 'Tap Save on a post to keep it here.',
              ),
            for (final post in s.items)
              PostCard(
                key: ValueKey(post.id),
                post: post,
                refresh: () => cubit.load(),
                onChanged: cubit.replace,
              ),
            if (s.error != null && s.items.isNotEmpty)
              ErrorPanel(
                s.error!,
                retry: () => cubit.load(more: s.cursor != null),
              ),
            if (s.loadingMore) const FeedSkeleton(),
            if (s.cursor != null && !s.loadingMore && s.error == null)
              TextButton(
                onPressed: () => cubit.load(more: true),
                child: const Text('Load more'),
              ),
          ],
        ),
      );
    },
  );
}

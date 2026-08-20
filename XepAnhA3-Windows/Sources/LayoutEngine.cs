namespace XepAnhA3.Windows;

internal static class LayoutEngine
{
    private static int EffectiveGapPixels(PageSpec spec)
    {
        return Math.Max(1, spec.GapPixels);
    }

    private sealed record PlacementOption(
        Piece Piece,
        ShapeProfile Profile,
        PieceRotation Rotation,
        int X,
        int Y,
        int ResultingRight,
        int ResultingBottom);

    private readonly record struct CompactRowKey(
        Guid LeftId,
        Guid RightId,
        PieceRotation LeftRotation,
        PieceRotation RightRotation);

    private sealed record CompactRow(
        PlacementOption[] Placements,
        int Width,
        int Height,
        PixelSpan?[] Columns,
        long SeamWaste);

    private sealed class WorkingPage
    {
        public List<Placement> Placements { get; } = [];
        public int?[] ExclusionRight { get; }
        public bool ReserveFullRectangle { get; }
        public int UsedRight { get; private set; }
        public int UsedBottom { get; private set; }
        public long PackedInkArea { get; private set; }
        public long CompactWaste { get; set; } = long.MaxValue;

        public WorkingPage(int pageHeight, bool reserveFullRectangle = true)
        {
            ExclusionRight = new int?[pageHeight];
            ReserveFullRectangle = reserveFullRectangle;
        }

        public void Add(PlacementOption option, PageSpec spec)
        {
            Placements.Add(new Placement(
                option.Piece,
                option.X,
                option.Y,
                option.Profile.Width,
                option.Profile.Height,
                option.Rotation));
            UsedRight = Math.Max(UsedRight, option.X + option.Profile.Width);
            UsedBottom = Math.Max(UsedBottom, option.Y + option.Profile.Height);
            PackedInkArea += option.Profile.InkArea;

            // Respect the requested clearance exactly. At 0 mm a single output
            // pixel remains so two production contours can never share a pixel.
            int gap = EffectiveGapPixels(spec);
            if (ReserveFullRectangle)
            {
                int startY = Math.Max(0, option.Y - gap);
                int endY = Math.Min(spec.PixelHeight - 1, option.Y + option.Profile.Height - 1 + gap);
                int right = option.X + option.Profile.Width - 1 + gap;
                for (int row = startY; row <= endY; row++)
                    ExclusionRight[row] = Math.Max(ExclusionRight[row] ?? int.MinValue, right);
            }
            else
            {
                for (int localY = 0; localY < option.Profile.Rows.Length; localY++)
                {
                    PixelSpan? span = option.Profile.Rows[localY];
                    if (span is null)
                        continue;
                    int pageY = option.Y + localY;
                    int startY = Math.Max(0, pageY - gap);
                    int endY = Math.Min(spec.PixelHeight - 1, pageY + gap);
                    int right = option.X + span.Value.Max + gap;
                    for (int row = startY; row <= endY; row++)
                        ExclusionRight[row] = Math.Max(ExclusionRight[row] ?? int.MinValue, right);
                }
            }
        }
    }

    public static List<LayoutPage> Arrange(IReadOnlyList<Piece> pieces, PageSpec spec)
    {
        if (pieces.Count == 0)
            return [];

        PieceRotation[] rotations = AllowedRotations(spec);
        int innerWidth = spec.PixelWidth - spec.MarginPixels * 2;
        int innerHeight = spec.PixelHeight - spec.MarginPixels * 2;

        foreach (Piece piece in pieces)
        {
            bool fits = PreservingOrientationRotations(piece, rotations).Any(rotation =>
            {
                ShapeProfile profile = piece.LayoutProfile(rotation, spec.Dpi);
                return profile.Width <= innerWidth && profile.Height <= innerHeight;
            });
            if (!fits)
            {
                throw new AppException(string.Format(
                    System.Globalization.CultureInfo.CurrentCulture,
                    "Vật thể “{0}” ({1:0.0} × {2:0.0} mm) lớn hơn vùng in {3}. Ứng dụng không tự thu nhỏ.",
                    piece.Name,
                    piece.WidthMM,
                    piece.HeightMM,
                    spec.PaperName));
            }
        }

        // Treat every imported file as an independent production set. A page
        // may only contain pieces that came from the same source file.
        var sourceGroups = new List<List<Piece>>();
        var sourceIndexes = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (Piece piece in pieces)
        {
            string source = Path.GetFullPath(piece.SourcePath);
            if (sourceIndexes.TryGetValue(source, out int index))
            {
                sourceGroups[index].Add(piece);
            }
            else
            {
                sourceIndexes[source] = sourceGroups.Count;
                sourceGroups.Add([piece]);
            }
        }

        var result = new List<LayoutPage>();
        foreach (List<Piece> sourceGroup in sourceGroups)
        {
            var remaining = sourceGroup.ToList();
            bool allowContourNesting = sourceGroup.Count is 2 or 4;
            while (remaining.Count > 0)
            {
                WorkingPage page = BestSinglePage(remaining, spec, rotations, allowContourNesting);
                if (page.Placements.Count == 0)
                {
                    Piece piece = remaining[0];
                    throw new AppException($"Vật thể “{piece.Name}” không thể xếp vào trang {spec.PaperName}.");
                }

                result.Add(CenteredPage(page, spec));
                var packedIds = page.Placements.Select(placement => placement.Piece.Id).ToHashSet();
                remaining.RemoveAll(piece => packedIds.Contains(piece.Id));
            }
        }
        return result;
    }

    private static LayoutPage CenteredPage(WorkingPage page, PageSpec spec)
    {
        if (page.Placements.Count == 0)
            return new LayoutPage([]);

        int minX = page.Placements.Min(placement => placement.X);
        int minY = page.Placements.Min(placement => placement.Y);
        int maxX = page.Placements.Max(placement => placement.X + placement.Width);
        int maxY = page.Placements.Max(placement => placement.Y + placement.Height);
        int contentWidth = maxX - minX;
        int contentHeight = maxY - minY;
        int printableWidth = spec.PixelWidth - spec.MarginPixels * 2;
        int printableHeight = spec.PixelHeight - spec.MarginPixels * 2;
        int centeredMinX = spec.MarginPixels + (printableWidth - contentWidth) / 2;
        int centeredMinY = spec.MarginPixels + (printableHeight - contentHeight) / 2;
        int offsetX = centeredMinX - minX;
        int offsetY = centeredMinY - minY;

        return new LayoutPage(page.Placements.Select(placement => placement with
        {
            X = placement.X + offsetX,
            Y = placement.Y + offsetY
        }));
    }

    private static WorkingPage BestSinglePage(
        IReadOnlyList<Piece> pieces,
        PageSpec spec,
        PieceRotation[] rotations,
        bool allowContourNesting)
    {
        List<Piece> ordered = pieces
            .OrderByDescending(piece => piece.LayoutProfile(PieceRotation.Degrees0, spec.Dpi).InkArea)
            .ToList();
        WorkingPage? best = null;

        foreach (Piece seed in ordered.Take(Math.Min(8, ordered.Count)))
        {
            foreach (PieceRotation rotation in PreservingOrientationRotations(seed, rotations))
            {
                ShapeProfile profile = seed.LayoutProfile(rotation, spec.Dpi);
                if (!FitsPage(profile, spec))
                    continue;

                var working = new WorkingPage(spec.PixelHeight, reserveFullRectangle: !allowContourNesting);
                working.Add(new PlacementOption(
                    seed,
                    profile,
                    rotation,
                    spec.MarginPixels,
                    spec.MarginPixels,
                    spec.MarginPixels + profile.Width,
                    spec.MarginPixels + profile.Height), spec);

                foreach (Piece piece in ordered.Where(piece => piece.Id != seed.Id))
                {
                    PlacementOption? option = BestPlacement(piece, working, spec, rotations);
                    if (option is not null)
                        working.Add(option, spec);
                }

                if (IsBetter(working, best))
                    best = working;
            }
        }

        WorkingPage? compactGrid = allowContourNesting && pieces.Count == 4
            ? BestCompactTwoByTwoPage(pieces, spec, rotations)
            : null;
        if (compactGrid is not null)
        {
            best = compactGrid;
        }
        else
        {
            WorkingPage? grid = BestTwoByTwoPage(pieces, spec, rotations);
            if (grid is not null && IsBetter(grid, best))
                best = grid;
        }

        return best ?? new WorkingPage(spec.PixelHeight, reserveFullRectangle: !allowContourNesting);
    }

    private static WorkingPage? BestCompactTwoByTwoPage(
        IReadOnlyList<Piece> pieces,
        PageSpec spec,
        PieceRotation[] rotations)
    {
        if (pieces.Count != 4)
            return null;

        int printableWidth = spec.PixelWidth - spec.MarginPixels * 2;
        int printableHeight = spec.PixelHeight - spec.MarginPixels * 2;
        int gap = EffectiveGapPixels(spec);
        WorkingPage? best = null;
        var rowCache = new Dictionary<CompactRowKey, List<CompactRow>>();

        List<CompactRow> CompactRows(
            Piece left,
            PieceRotation leftRotation,
            Piece right,
            PieceRotation rightRotation)
        {
            var key = new CompactRowKey(left.Id, right.Id, leftRotation, rightRotation);
            if (rowCache.TryGetValue(key, out List<CompactRow>? cached))
                return cached;

            var leftItem = new PlacementOption(
                left,
                left.LayoutProfile(leftRotation, spec.Dpi),
                leftRotation,
                0,
                0,
                0,
                0);
            var rightItem = new PlacementOption(
                right,
                right.LayoutProfile(rightRotation, spec.Dpi),
                rightRotation,
                0,
                0,
                0,
                0);
            int heightDifference = leftItem.Profile.Height - rightItem.Profile.Height;
            int[] offsets = [0, heightDifference / 2, heightDifference];
            List<CompactRow> rows = offsets
                .Distinct()
                .Order()
                .Select(offset => BuildCompactRow(leftItem, rightItem, offset, gap))
                .ToList();
            rowCache[key] = rows;
            return rows;
        }

        for (int first = 0; first < 4; first++)
        for (int second = 0; second < 4; second++)
        for (int third = 0; third < 4; third++)
        {
            if (second == first || third == first || third == second)
                continue;
            int fourth = Enumerable.Range(0, 4).First(index => index != first && index != second && index != third);
            Piece[] orderedPieces = [pieces[first], pieces[second], pieces[third], pieces[fourth]];

            PieceRotation[] rotation0 = PreservingOrientationRotations(orderedPieces[0], rotations);
            PieceRotation[] rotation1 = PreservingOrientationRotations(orderedPieces[1], rotations);
            PieceRotation[] rotation2 = PreservingOrientationRotations(orderedPieces[2], rotations);
            PieceRotation[] rotation3 = PreservingOrientationRotations(orderedPieces[3], rotations);

            foreach (PieceRotation firstRotation in rotation0)
            foreach (PieceRotation secondRotation in rotation1)
            {
                List<CompactRow> topRows = CompactRows(
                    orderedPieces[0],
                    firstRotation,
                    orderedPieces[1],
                    secondRotation);

                foreach (PieceRotation thirdRotation in rotation2)
                foreach (PieceRotation fourthRotation in rotation3)
                {
                    List<CompactRow> bottomRows = CompactRows(
                        orderedPieces[2],
                        thirdRotation,
                        orderedPieces[3],
                        fourthRotation);

                    foreach (CompactRow topRow in topRows.Where(row => row.Width <= printableWidth))
                    foreach (CompactRow bottomRow in bottomRows.Where(row => row.Width <= printableWidth))
                    {
                        int centeredX = (topRow.Width - bottomRow.Width) / 2;
                        int rightAlignedX = topRow.Width - bottomRow.Width;
                        int oneMillimetre = Math.Max(
                            1,
                            (int)Math.Round(spec.Dpi / 25.4, MidpointRounding.AwayFromZero));
                        int[] staggerMM = [-12, -8, -6, -4, -2, 0, 2, 4, 6, 8, 12];
                        IEnumerable<int> xValues = new[] { 0, rightAlignedX, centeredX }
                            .Concat(staggerMM.Select(value => centeredX + value * oneMillimetre))
                            .Distinct()
                            .Order();

                        foreach (int bottomX in xValues)
                        {
                            WorkingPage? page = BuildCompactPage(
                                topRow,
                                bottomRow,
                                bottomX,
                                printableWidth,
                                printableHeight,
                                spec,
                                gap);
                            if (page is not null && IsBetterCompactGrid(page, best, spec))
                                best = page;
                        }
                    }
                }
            }
        }
        return best;
    }

    private static CompactRow BuildCompactRow(
        PlacementOption left,
        PlacementOption right,
        int rightYOffset,
        int gap)
    {
        int leftY = Math.Max(0, -rightYOffset);
        int rightY = Math.Max(0, rightYOffset);
        int rightX = 0;

        for (int leftLocalY = 0; leftLocalY < left.Profile.Rows.Length; leftLocalY++)
        {
            PixelSpan? leftSpan = left.Profile.Rows[leftLocalY];
            if (leftSpan is null)
                continue;

            int pageY = leftY + leftLocalY;
            int minRightY = Math.Max(0, pageY - gap - rightY);
            int maxRightY = Math.Min(right.Profile.Height - 1, pageY + gap - rightY);
            if (minRightY > maxRightY)
                continue;

            for (int rightLocalY = minRightY; rightLocalY <= maxRightY; rightLocalY++)
            {
                PixelSpan? rightSpan = right.Profile.Rows[rightLocalY];
                if (rightSpan is null)
                    continue;
                rightX = Math.Max(rightX, leftSpan.Value.Max + gap + 1 - rightSpan.Value.Min);
            }
        }

        PlacementOption positionedLeft = left with
        {
            X = 0,
            Y = leftY,
            ResultingRight = left.Profile.Width,
            ResultingBottom = leftY + left.Profile.Height
        };
        PlacementOption positionedRight = right with
        {
            X = rightX,
            Y = rightY,
            ResultingRight = rightX + right.Profile.Width,
            ResultingBottom = rightY + right.Profile.Height
        };
        int width = Math.Max(positionedLeft.ResultingRight, positionedRight.ResultingRight);
        int height = Math.Max(positionedLeft.ResultingBottom, positionedRight.ResultingBottom);
        var columns = new PixelSpan?[width];
        long seamWaste = 0;

        for (int pageY = 0; pageY < height; pageY++)
        {
            int leftLocalY = pageY - leftY;
            int rightLocalY = pageY - rightY;
            if (leftLocalY < 0 || leftLocalY >= left.Profile.Height ||
                rightLocalY < 0 || rightLocalY >= right.Profile.Height)
                continue;

            PixelSpan? leftSpan = left.Profile.Rows[leftLocalY];
            PixelSpan? rightSpan = right.Profile.Rows[rightLocalY];
            if (leftSpan is null || rightSpan is null)
                continue;

            int whiteGap = rightX + rightSpan.Value.Min - leftSpan.Value.Max - 1;
            seamWaste += Math.Max(0, whiteGap - gap);
        }

        foreach (PlacementOption item in new[] { positionedLeft, positionedRight })
        {
            for (int localX = 0; localX < item.Profile.Columns.Length; localX++)
            {
                PixelSpan? span = item.Profile.Columns[localX];
                if (span is null)
                    continue;

                int x = item.X + localX;
                var shifted = new PixelSpan(item.Y + span.Value.Min, item.Y + span.Value.Max);
                PixelSpan? existing = columns[x];
                columns[x] = existing is null
                    ? shifted
                    : new PixelSpan(
                        Math.Min(existing.Value.Min, shifted.Min),
                        Math.Max(existing.Value.Max, shifted.Max));
            }
        }

        return new CompactRow(
            [positionedLeft, positionedRight],
            width,
            height,
            columns,
            seamWaste);
    }

    private static WorkingPage? BuildCompactPage(
        CompactRow top,
        CompactRow bottom,
        int bottomX,
        int printableWidth,
        int printableHeight,
        PageSpec spec,
        int gap)
    {
        int bottomY = RequiredBottomYOffset(top.Columns, bottom.Columns, bottomX, gap);
        int minX = Math.Min(0, bottomX);
        int maxX = Math.Max(top.Width, bottomX + bottom.Width);
        int width = maxX - minX;
        int height = Math.Max(top.Height, bottomY + bottom.Height);
        if (width > printableWidth || height > printableHeight)
            return null;

        int normalizeX = -minX + spec.MarginPixels;
        int normalizeY = spec.MarginPixels;
        PlacementOption[] topItems = top.Placements.Select(item => item with
        {
            X = item.X + normalizeX,
            Y = item.Y + normalizeY,
            ResultingRight = item.X + normalizeX + item.Profile.Width,
            ResultingBottom = item.Y + normalizeY + item.Profile.Height
        }).ToArray();
        PlacementOption[] bottomItems = bottom.Placements.Select(item => item with
        {
            X = item.X + bottomX + normalizeX,
            Y = item.Y + bottomY + normalizeY,
            ResultingRight = item.X + bottomX + normalizeX + item.Profile.Width,
            ResultingBottom = item.Y + bottomY + normalizeY + item.Profile.Height
        }).ToArray();

        var page = new WorkingPage(spec.PixelHeight, reserveFullRectangle: false);
        foreach (PlacementOption item in topItems.Concat(bottomItems))
            page.Add(item, spec);
        page.CompactWaste = top.SeamWaste + bottom.SeamWaste + VerticalSeamWaste(
            top.Columns,
            bottom.Columns,
            bottomX,
            bottomY,
            gap);
        return page;
    }

    private static long VerticalSeamWaste(
        IReadOnlyList<PixelSpan?> topColumns,
        IReadOnlyList<PixelSpan?> bottomColumns,
        int bottomX,
        int bottomY,
        int gap)
    {
        long waste = 0;
        for (int topX = 0; topX < topColumns.Count; topX++)
        {
            PixelSpan? topSpan = topColumns[topX];
            if (topSpan is null)
                continue;

            int bottomLocalX = topX - bottomX;
            if (bottomLocalX < 0 || bottomLocalX >= bottomColumns.Count)
                continue;
            PixelSpan? bottomSpan = bottomColumns[bottomLocalX];
            if (bottomSpan is null)
                continue;

            int whiteGap = bottomY + bottomSpan.Value.Min - topSpan.Value.Max - 1;
            waste += Math.Max(0, whiteGap - gap);
        }
        return waste;
    }

    private static int RequiredBottomYOffset(
        IReadOnlyList<PixelSpan?> topColumns,
        IReadOnlyList<PixelSpan?> bottomColumns,
        int bottomX,
        int gap)
    {
        if (bottomColumns.Count == 0)
            return 0;

        var deque = new int[bottomColumns.Count];
        int head = 0;
        int tail = 0;
        int nextToAdd = 0;
        int requiredY = 0;

        for (int topX = 0; topX < topColumns.Count; topX++)
        {
            int windowRight = Math.Min(bottomColumns.Count - 1, topX + gap - bottomX);
            while (nextToAdd <= windowRight)
            {
                PixelSpan? candidate = bottomColumns[nextToAdd];
                if (candidate is not null)
                {
                    int value = candidate.Value.Min;
                    while (head < tail)
                    {
                        PixelSpan? last = bottomColumns[deque[tail - 1]];
                        if (last is null || last.Value.Min < value)
                            break;
                        tail--;
                    }
                    deque[tail++] = nextToAdd;
                }
                nextToAdd++;
            }

            int windowLeft = Math.Max(0, topX - gap - bottomX);
            while (head < tail && deque[head] < windowLeft)
                head++;

            PixelSpan? topSpan = topColumns[topX];
            if (topSpan is null || head >= tail)
                continue;
            PixelSpan? bottomSpan = bottomColumns[deque[head]];
            if (bottomSpan is null)
                continue;
            requiredY = Math.Max(requiredY, topSpan.Value.Max + gap + 1 - bottomSpan.Value.Min);
        }
        return requiredY;
    }

    private static WorkingPage? BestTwoByTwoPage(
        IReadOnlyList<Piece> pieces,
        PageSpec spec,
        PieceRotation[] rotations)
    {
        IEnumerable<IGrouping<string, Piece>> groups = pieces.GroupBy(
            piece => Path.GetFullPath(piece.SourcePath),
            StringComparer.OrdinalIgnoreCase);
        WorkingPage? best = null;

        foreach (IGrouping<string, Piece> group in groups.Where(group => group.Count() >= 4))
        {
            List<PlacementOption> allItems = [];
            foreach (Piece piece in group)
            {
                var candidates = PreservingOrientationRotations(piece, rotations)
                    .Select(rotation => (Rotation: rotation, Profile: piece.LayoutProfile(rotation, spec.Dpi)))
                    .ToList();
                var upright = candidates.Where(item => item.Profile.Height >= item.Profile.Width).ToList();
                var preferred = (upright.Count > 0 ? upright : candidates)
                    .OrderBy(item => (int)item.Rotation)
                    .First();
                allItems.Add(new PlacementOption(piece, preferred.Profile, preferred.Rotation, 0, 0, 0, 0));
            }

            for (int firstItem = 0; firstItem < allItems.Count - 3; firstItem++)
            for (int secondItem = firstItem + 1; secondItem < allItems.Count - 2; secondItem++)
            for (int thirdItem = secondItem + 1; thirdItem < allItems.Count - 1; thirdItem++)
            for (int fourthItem = thirdItem + 1; fourthItem < allItems.Count; fourthItem++)
            {
                PlacementOption[] items =
                [
                    allItems[firstItem],
                    allItems[secondItem],
                    allItems[thirdItem],
                    allItems[fourthItem]
                ];

                for (int first = 0; first < 4; first++)
                for (int second = 0; second < 4; second++)
                for (int third = 0; third < 4; third++)
                {
                    if (second == first || third == first || third == second)
                        continue;
                    int fourth = Enumerable.Range(0, 4).First(index => index != first && index != second && index != third);
                    PlacementOption[] order = [items[first], items[second], items[third], items[fourth]];
                    int layoutGap = EffectiveGapPixels(spec);
                    int row1Width = order[0].Profile.Width + layoutGap + order[1].Profile.Width;
                    int row2Width = order[2].Profile.Width + layoutGap + order[3].Profile.Width;
                    int row1Height = Math.Max(order[0].Profile.Height, order[1].Profile.Height);
                    int row2Height = Math.Max(order[2].Profile.Height, order[3].Profile.Height);
                    int totalHeight = row1Height + layoutGap + row2Height;
                    int printableWidth = spec.PixelWidth - spec.MarginPixels * 2;
                    int printableHeight = spec.PixelHeight - spec.MarginPixels * 2;

                    if (row1Width > printableWidth || row2Width > printableWidth || totalHeight > printableHeight)
                        continue;

                    var page = new WorkingPage(spec.PixelHeight);
                    AddGridRow(order[..2], row1Width, row1Height, spec.MarginPixels, page, spec);
                    AddGridRow(order[2..], row2Width, row2Height, spec.MarginPixels + row1Height + layoutGap, page, spec);
                    if (IsBetter(page, best))
                        best = page;
                }
            }
        }
        return best;
    }

    private static void AddGridRow(
        IReadOnlyList<PlacementOption> items,
        int rowWidth,
        int rowHeight,
        int y,
        WorkingPage page,
        PageSpec spec)
    {
        int printableWidth = spec.PixelWidth - spec.MarginPixels * 2;
        int layoutGap = EffectiveGapPixels(spec);
        int x = spec.MarginPixels + (printableWidth - rowWidth) / 2;
        foreach (PlacementOption item in items)
        {
            int itemY = y + (rowHeight - item.Profile.Height) / 2;
            page.Add(new PlacementOption(
                item.Piece,
                item.Profile,
                item.Rotation,
                x,
                itemY,
                x + item.Profile.Width,
                itemY + item.Profile.Height), spec);
            x += item.Profile.Width + layoutGap;
        }
    }

    private static PlacementOption? BestPlacement(
        Piece piece,
        WorkingPage page,
        PageSpec spec,
        PieceRotation[] rotations)
    {
        PlacementOption? best = null;
        int minY = spec.MarginPixels;
        int rightLimit = spec.PixelWidth - spec.MarginPixels;
        int bottomLimit = spec.PixelHeight - spec.MarginPixels;
        int step = Math.Max(1, (int)Math.Floor(spec.Dpi / 150));

        foreach (PieceRotation rotation in PreservingOrientationRotations(piece, rotations))
        {
            ShapeProfile profile = piece.LayoutProfile(rotation, spec.Dpi);
            if (!FitsPage(profile, spec))
                continue;
            int maxY = bottomLimit - profile.Height;
            if (maxY < minY)
                continue;

            for (int y = minY; ; y = Math.Min(maxY, y + step))
            {
                int x = spec.MarginPixels;
                if (page.ReserveFullRectangle)
                {
                    for (int localY = 0; localY < profile.Height; localY++)
                    {
                        int? occupiedRight = page.ExclusionRight[y + localY];
                        if (occupiedRight is null)
                            continue;
                        x = Math.Max(x, occupiedRight.Value + 1);
                        if (x + profile.Width > rightLimit)
                            break;
                    }
                }
                else
                {
                    for (int localY = 0; localY < profile.Rows.Length; localY++)
                    {
                        PixelSpan? span = profile.Rows[localY];
                        int? occupiedRight = page.ExclusionRight[y + localY];
                        if (span is null || occupiedRight is null)
                            continue;
                        x = Math.Max(x, occupiedRight.Value - span.Value.Min + 1);
                        if (x + profile.Width > rightLimit)
                            break;
                    }
                }

                if (x + profile.Width <= rightLimit)
                {
                    var option = new PlacementOption(
                        piece,
                        profile,
                        rotation,
                        x,
                        y,
                        Math.Max(page.UsedRight, x + profile.Width),
                        Math.Max(page.UsedBottom, y + profile.Height));
                    if (best is null ||
                        option.ResultingBottom < best.ResultingBottom ||
                        (option.ResultingBottom == best.ResultingBottom && option.ResultingRight < best.ResultingRight))
                    {
                        best = option;
                    }
                }

                if (y == maxY)
                    break;
            }
        }
        return best;
    }

    private static bool IsBetter(WorkingPage candidate, WorkingPage? current)
    {
        if (current is null)
            return true;
        if (candidate.Placements.Count != current.Placements.Count)
            return candidate.Placements.Count > current.Placements.Count;
        if (candidate.PackedInkArea != current.PackedInkArea)
            return candidate.PackedInkArea > current.PackedInkArea;
        if (candidate.UsedBottom != current.UsedBottom)
            return candidate.UsedBottom < current.UsedBottom;
        return candidate.UsedRight < current.UsedRight;
    }

    private static bool IsBetterCompactGrid(WorkingPage candidate, WorkingPage? current, PageSpec spec)
    {
        if (current is null)
            return true;
        if (candidate.Placements.Count != current.Placements.Count)
            return candidate.Placements.Count > current.Placements.Count;

        (int Width, int Height) candidateBounds = PlacementBounds(candidate);
        (int Width, int Height) currentBounds = PlacementBounds(current);
        int printableWidth = spec.PixelWidth - spec.MarginPixels * 2;
        int printableHeight = spec.PixelHeight - spec.MarginPixels * 2;
        int candidateEdgeSlack = Math.Min(
            printableWidth - candidateBounds.Width,
            printableHeight - candidateBounds.Height);
        int currentEdgeSlack = Math.Min(
            printableWidth - currentBounds.Width,
            printableHeight - currentBounds.Height);
        long edgeRewardWeight = Math.Max(1, Math.Min(printableWidth, printableHeight) / 3);
        long candidateScore = candidate.CompactWaste +
            (long)candidateBounds.Width * candidateBounds.Height / 8 -
            candidateEdgeSlack * edgeRewardWeight;
        long currentScore = current.CompactWaste +
            (long)currentBounds.Width * currentBounds.Height / 8 -
            currentEdgeSlack * edgeRewardWeight;
        if (candidateScore != currentScore)
            return candidateScore < currentScore;
        if (candidateEdgeSlack != currentEdgeSlack)
            return candidateEdgeSlack > currentEdgeSlack;
        if (candidateBounds.Width != currentBounds.Width)
            return candidateBounds.Width < currentBounds.Width;
        if (candidateBounds.Height != currentBounds.Height)
            return candidateBounds.Height < currentBounds.Height;
        if (candidate.UsedBottom != current.UsedBottom)
            return candidate.UsedBottom < current.UsedBottom;
        return candidate.UsedRight < current.UsedRight;
    }

    private static (int Width, int Height) PlacementBounds(WorkingPage page)
    {
        if (page.Placements.Count == 0)
            return (0, 0);

        int minX = page.Placements.Min(placement => placement.X);
        int minY = page.Placements.Min(placement => placement.Y);
        int maxX = page.Placements.Max(placement => placement.X + placement.Width);
        int maxY = page.Placements.Max(placement => placement.Y + placement.Height);
        return (maxX - minX, maxY - minY);
    }

    private static bool FitsPage(ShapeProfile profile, PageSpec spec) =>
        profile.Width <= spec.PixelWidth - spec.MarginPixels * 2 &&
        profile.Height <= spec.PixelHeight - spec.MarginPixels * 2;

    private static PieceRotation[] AllowedRotations(PageSpec spec) =>
        spec.AllowRotation
            ? [PieceRotation.Degrees0, PieceRotation.Degrees90, PieceRotation.Degrees180, PieceRotation.Degrees270]
            : [PieceRotation.Degrees0];

    private static PieceRotation[] PreservingOrientationRotations(
        Piece piece,
        PieceRotation[] rotations)
    {
        if (piece.PixelWidth == piece.PixelHeight)
            return rotations;

        PieceRotation[] preserved = rotations
            .Where(rotation => rotation is PieceRotation.Degrees0 or PieceRotation.Degrees180)
            .ToArray();
        return preserved.Length > 0 ? preserved : [PieceRotation.Degrees0];
    }

}

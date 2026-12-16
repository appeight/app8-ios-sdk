import UIKit

/// The compositional layout of every collection. During an animated update with a direction
/// (collections.md, "Animated Changes"), removed sections leave and added ones enter sideways;
/// any other update animates as UIKit does.
@MainActor
class SlidingCompositionalLayout: UICollectionViewCompositionalLayout {

    /// +1: added sections come from the trailing edge, -1: from the leading edge, 0: no slide.
    var slideDirection = 0
    private var entering: Set<Int> = []
    private var leaving: Set<Int> = []

    override func prepare(forCollectionViewUpdates updateItems: [UICollectionViewUpdateItem]) {
        super.prepare(forCollectionViewUpdates: updateItems)
        guard slideDirection != 0 else { return }
        for item in updateItems {
            // A whole section is reported with item NSNotFound; single items keep UIKit's animation.
            if item.updateAction == .insert, let path = item.indexPathAfterUpdate, path.item == NSNotFound {
                entering.insert(path.section)
            } else if item.updateAction == .delete, let path = item.indexPathBeforeUpdate, path.item == NSNotFound {
                leaving.insert(path.section)
            }
        }
    }

    override func finalizeCollectionViewUpdates() {
        super.finalizeCollectionViewUpdates()
        entering = []
        leaving = []
    }

    override func initialLayoutAttributesForAppearingItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        slid(super.initialLayoutAttributesForAppearingItem(at: indexPath), entering, 1)
    }

    override func finalLayoutAttributesForDisappearingItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        slid(super.finalLayoutAttributesForDisappearingItem(at: indexPath), leaving, -1)
    }

    override func initialLayoutAttributesForAppearingSupplementaryElement(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        slid(super.initialLayoutAttributesForAppearingSupplementaryElement(ofKind: kind, at: indexPath), entering, 1)
    }

    override func finalLayoutAttributesForDisappearingSupplementaryElement(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        slid(super.finalLayoutAttributesForDisappearingSupplementaryElement(ofKind: kind, at: indexPath), leaving, -1)
    }

    private func slid(_ attributes: UICollectionViewLayoutAttributes?, _ sections: Set<Int>, _ side: CGFloat) -> UICollectionViewLayoutAttributes? {
        guard slideDirection != 0, let attributes, sections.contains(attributes.indexPath.section),
              let copy = attributes.copy() as? UICollectionViewLayoutAttributes, let collectionView else { return attributes }
        let mirrored: CGFloat = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        copy.alpha = 0
        copy.transform = CGAffineTransform(translationX: side * mirrored * CGFloat(slideDirection) * collectionView.bounds.width, y: 0)
        return copy
    }

    // MARK: - Section backgrounds

    /// UIKit's section background covers the header too; the card starts below it.
    private func belowHeader(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard attributes.representedElementCategory == .decorationView,
              attributes.representedElementKind == SectionBackgroundView.kind,
              let header = super.layoutAttributesForSupplementaryView(
                  ofKind: UICollectionView.elementKindSectionHeader, at: IndexPath(item: 0, section: attributes.indexPath.section)
              ),
              let copy = attributes.copy() as? UICollectionViewLayoutAttributes else { return attributes }
        copy.frame.origin.y += header.frame.height
        copy.frame.size.height -= header.frame.height
        return copy
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        super.layoutAttributesForElements(in: rect)?.map(belowHeader)
    }

    override func layoutAttributesForDecorationView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        super.layoutAttributesForDecorationView(ofKind: elementKind, at: indexPath).map(belowHeader)
    }
}

/// The card behind a section's items (`background` of its layout). Layouts create decoration views
/// themselves, so it reads its style from the collection it lands in.
final class SectionBackgroundView: UICollectionReusableView {
    static let kind = "app8.section-background"

    private let materialView = MaterialView()
    private var section = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(materialView)
        materialView.cMakeEqualToSuperview()
    }

    required init?(coder: NSCoder) { nil }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        section = layoutAttributes.indexPath.section
        update()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        update()
    }

    private func update() {
        var view = superview
        while let current = view, !(current is CCollectionView) { view = current.superview }
        guard let collection = view as? CCollectionView else { return }
        let style = collection.sectionLayout(at: section)?.background?.style
        if let material = style?.material { materialView.update(material: material) }
        materialView.isHidden = style?.material == nil
        alpha = style?.alpha ?? 1
    }
}

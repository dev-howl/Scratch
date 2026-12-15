import Foundation

/// A stroke keeps the first cell's action even if the pointer doubles back.
public struct DrumStroke {
    public struct Cell: Hashable {
        public let row: Int, column: Int
        public init(_ row: Int, _ column: Int) { self.row = row; self.column = column }
    }
    private var last: Cell?
    private var visited: Set<Cell> = []
    public private(set) var adding = true
    public init() {}
    public mutating func visit(_ cell: Cell, occupied: Bool) -> [Cell] {
        let start = last ?? cell
        if last == nil { adding = !occupied }
        last = cell
        let dx = cell.column-start.column, dy = cell.row-start.row
        let count = max(1,abs(dx),abs(dy))
        var changes: [Cell] = []
        for i in 0...count {
            let t = Double(i)/Double(count)
            let next = Cell(start.row+Int((Double(dy)*t).rounded()),start.column+Int((Double(dx)*t).rounded()))
            if visited.insert(next).inserted { changes.append(next) }
        }
        return changes
    }
}

public extension DrumKit {
    func withoutPattern() -> DrumKit {
        var blank = self
        blank.name = "DRUM"
        blank.pattern = DrumPattern()
        return blank
    }
}

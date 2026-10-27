//
//  File: RBHeapCandidate.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

struct RBHeapCandidate: Equatable {
    let index: UInt32
    let capacity: UInt32

    // Capacity is the only comparison key. Partitioning can reorder equal
    // capacities, so adding an index tie-break would change allocation order.
    static func sort(_ values: inout RBVector<32, Self>) {
        guard values.count > 1 else { return }
        let depth = 2 * (Int.bitWidth - 1 - values.count.leadingZeroBitCount)
        sort(&values, first: 0, last: values.count, depth: depth, leftmost: true)
    }

    static func sort(_ a: inout RBVector<32, Self>, first: Int, last: Int, depth: Int, leftmost: Bool) {
        var first = first
        var last = last
        var depth = depth
        var leftmost = leftmost
        while true {
            let count = last - first
            if count <= 5 {
                smallSort(&a, first: first, count: count)
                return
            }
            if count < 24 {
                insertionSort(&a, first: first, last: last, guarded: leftmost)
                return
            }
            if depth == 0 {
                heapSort(&a, first: first, last: last)
                return
            }
            depth -= 1
            let middle = first + count / 2
            if count > 128 {
                sort3(&a, first, middle, last - 1)
                sort3(&a, first + 1, middle - 1, last - 2)
                sort3(&a, first + 2, middle + 1, last - 3)
                sort3(&a, middle - 1, middle, middle + 1)
                a.swapAt(first, middle)
            } else {
                sort3(&a, middle, first, last - 1)
            }
            if !leftmost && a[first - 1].capacity >= a[first].capacity {
                first = partitionLeft(&a, first: first, last: last)
                continue
            }
            let (pivot, partitioned) = partitionRight(&a, first: first, last: last)
            if partitioned {
                let left = incompleteInsertion(&a, first: first, last: pivot)
                if incompleteInsertion(&a, first: pivot + 1, last: last) {
                    if left { return }
                    last = pivot
                    continue
                } else if left {
                    first = pivot + 1
                    continue
                }
            }
            sort(&a, first: first, last: pivot, depth: depth, leftmost: leftmost)
            leftmost = false
            first = pivot + 1
        }
    }

    private static func sort3(_ a: inout RBVector<32, Self>, _ x: Int, _ y: Int, _ z: Int) {
        if a[y].capacity >= a[x].capacity {
            if a[z].capacity >= a[y].capacity { return }
            a.swapAt(y, z)
            if a[y].capacity < a[x].capacity { a.swapAt(x, y) }
        } else if a[z].capacity < a[y].capacity {
            a.swapAt(x, z)
        } else {
            a.swapAt(x, y)
            if a[z].capacity < a[y].capacity { a.swapAt(y, z) }
        }
    }

    private static func smallSort(_ a: inout RBVector<32, Self>, first: Int, count: Int) {
        if count < 2 { return }
        if count == 2 {
            if a[first + 1].capacity < a[first].capacity { a.swapAt(first, first + 1) }
            return
        }
        sort3(&a, first, first + 1, first + 2)
        for i in (first + 3)..<(first + count) {
            var j = i
            while j > first && a[j].capacity < a[j - 1].capacity {
                a.swapAt(j, j - 1)
                j -= 1
            }
        }
    }

    private static func insertionSort(_ a: inout RBVector<32, Self>, first: Int, last: Int, guarded: Bool) {
        for i in (first + 1)..<last {
            let value = a[i]
            var j = i
            while (!guarded || j > first) && value.capacity < a[j - 1].capacity {
                a[j] = a[j - 1]
                j -= 1
            }
            a[j] = value
        }
    }

    private static func incompleteInsertion(_ a: inout RBVector<32, Self>, first: Int, last: Int) -> Bool {
        if last - first <= 5 {
            smallSort(&a, first: first, count: last - first)
            return true
        }
        sort3(&a, first, first + 1, first + 2)
        var changes = 0
        for i in (first + 3)..<last where a[i].capacity < a[i - 1].capacity {
            let value = a[i]
            var j = i
            repeat {
                a[j] = a[j - 1]
                j -= 1
            } while j > first && value.capacity < a[j - 1].capacity
            a[j] = value
            changes += 1
            if changes == 8 { return i + 1 == last }
        }
        return true
    }

    private static func partitionRight(_ a: inout RBVector<32, Self>, first: Int, last: Int) -> (Int, Bool) {
        let pivot = a[first]
        var low = first
        var high = last
        repeat { low += 1 } while a[low].capacity < pivot.capacity
        if low == first + 1 {
            while low < high {
                high -= 1
                if a[high].capacity < pivot.capacity { break }
            }
        } else {
            repeat { high -= 1 } while a[high].capacity >= pivot.capacity
        }
        let partitioned = low >= high
        while low < high {
            a.swapAt(low, high)
            repeat { low += 1 } while a[low].capacity < pivot.capacity
            repeat { high -= 1 } while a[high].capacity >= pivot.capacity
        }
        let destination = low - 1
        if first != destination { a[first] = a[destination] }
        a[destination] = pivot
        return (destination, partitioned)
    }

    private static func partitionLeft(_ a: inout RBVector<32, Self>, first: Int, last: Int) -> Int {
        let pivot = a[first]
        var low = first
        var high = last
        if pivot.capacity < a[last - 1].capacity {
            repeat { low += 1 } while pivot.capacity >= a[low].capacity
        } else {
            repeat { low += 1 } while low < high && pivot.capacity >= a[low].capacity
        }
        if low < high {
            repeat { high -= 1 } while pivot.capacity < a[high].capacity
        }
        while low < high {
            a.swapAt(low, high)
            repeat { low += 1 } while pivot.capacity >= a[low].capacity
            repeat { high -= 1 } while pivot.capacity < a[high].capacity
        }
        if first != low - 1 { a[first] = a[low - 1] }
        a[low - 1] = pivot
        return low
    }

    private static func heapSort(_ a: inout RBVector<32, Self>, first: Int, last: Int) {
        let count = last - first
        for start in stride(from: (count - 2) / 2, through: 0, by: -1) {
            var hole = start
            let value = a[first + hole]
            while hole <= (count - 2) / 2 {
                var child = hole * 2 + 1
                if child + 1 < count && a[first + child].capacity < a[first + child + 1].capacity {
                    child += 1
                }
                if a[first + child].capacity < value.capacity { break }
                a[first + hole] = a[first + child]
                hole = child
            }
            a[first + hole] = value
        }
        for length in stride(from: count, through: 2, by: -1) {
            let top = a[first]
            var hole = 0
            repeat {
                var child = hole * 2 + 1
                if child + 1 < length && a[first + child].capacity < a[first + child + 1].capacity {
                    child += 1
                }
                a[first + hole] = a[first + child]
                hole = child
            } while hole <= (length - 2) / 2
            if hole == length - 1 {
                a[first + hole] = top
            } else {
                let value = a[first + length - 1]
                a[first + length - 1] = top
                while hole > 0 && a[first + (hole - 1) / 2].capacity < value.capacity {
                    a[first + hole] = a[first + (hole - 1) / 2]
                    hole = (hole - 1) / 2
                }
                a[first + hole] = value
            }
        }
    }
}

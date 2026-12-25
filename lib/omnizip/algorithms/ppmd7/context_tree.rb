# frozen_string_literal: true

# Copyright (C) 2025 Ribose Inc.
#
# Permission is hereby granted, free of charge, to any person obtaining a
# copy of this software and associated documentation files (the "Software"),
# to deal in the Software without restriction, including without limitation
# the rights to use, copy, modify, merge, publish, distribute, sublicense,
# and/or sell copies of the Software, and to permit persons to whom the
# Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included
# in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
# THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
# FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
# DEALINGS IN THE SOFTWARE.

module Omnizip
  module Algorithms
    class PPMd7 < Algorithm
      # The PPMd context tree: an arena of Context nodes rooted at
      # +ROOT+ (id 1; id 0 is NULL). Node ids are arena indices, so the
      # arena's allocation order is the ground truth — the port keeps
      # the Rust engine's exact allocation and eviction (arena-full)
      # behaviour so both tiers produce the same bitstream.
      class ContextTree
        NULL = 0
        ROOT = 1

        attr_reader :max_order

        def initialize(max_order, max_nodes)
          @nodes = [Context.new, Context.new] # NULL, ROOT
          @max_nodes = max_nodes
          @max_order = max_order.clamp(1, 16)
          @next_free = 2
        end

        # Fraction of the node arena in use.
        def utilisation
          @next_free.to_f / @max_nodes
        end

        def node(id)
          @nodes[id.zero? ? 0 : id]
        end

        # Walk +ctx+ (most recent byte first) from the root as far as
        # the tree has children; returns [deepest_node_id, depth].
        def walk(ctx)
          id = ROOT
          depth = 0
          ctx.each do |byte|
            nxt = node(id).child(byte)
            break if nxt == NULL

            id = nxt
            depth += 1
          end
          [id, depth]
        end

        # Record +symbol+ at every context along +ctx+ (the root plus
        # each prefix), creating nodes only while the parent context has
        # been observed enough times (CREATE_MIN_PARENT_OBS).
        def add_to_all_suffixes(ctx, symbol, position)
          depth = [ctx.length, @max_order].min
          root = node(ROOT)
          root.add_observation(symbol)
          root.last_used = position
          return if depth.zero?

          start = ctx.length - depth
          id = ROOT
          ctx[start..].each do |byte|
            if node(id).child(byte) == NULL && node(id).total <= Constants::CREATE_MIN_PARENT_OBS
              return
            end

            id = child_mut(id, byte)
            return if id == NULL

            n = node(id)
            n.add_observation(symbol)
            n.last_used = position
          end
        end

        def rescale_all
          @nodes.each(&:rescale)
        end

        def reset
          @nodes = [Context.new, Context.new]
          @next_free = 2
        end

        private

        def alloc
          return NULL if @next_free >= @max_nodes

          id = @next_free
          @nodes << Context.new if @nodes.length <= id
          @next_free += 1
          id
        end

        def child_mut(parent, byte)
          existing = node(parent).child(byte)
          return existing unless existing == NULL

          new_id = alloc
          return NULL if new_id == NULL

          node(new_id).suffix = parent
          node(parent).children << [byte, new_id]
          new_id
        end
      end
    end
  end
end

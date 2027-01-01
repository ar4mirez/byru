//! How many of Prism's nodes are one inside another, asked of its tree.
//!
//! Prism frees its tree, and `ruby_prism::Visit` walks it, in code that cannot
//! ask for more native stack as it goes. What it takes is known once the tree
//! has been walked by something that can, which is this: Prism's own
//! `pm_visit_child_nodes`, with [`stack::deeper`] at every node.

#![allow(unsafe_code)]

use std::ffi::c_void;

use byru_ast::stack;
use ruby_prism_sys::pm_node_t;

unsafe extern "C" {
    fn pm_visit_child_nodes(
        node: *const pm_node_t,
        visitor: unsafe extern "C" fn(*const pm_node_t, *mut c_void) -> bool,
        data: *mut c_void,
    );
}

/// A count of nodes, kept on the way down a tree.
#[derive(Default)]
pub(crate) struct Depth {
    /// How many are open.
    open: u32,
    /// The most that were.
    most: u32,
}

impl Depth {
    /// Count one node, and what `children` goes down into below it.
    pub(crate) fn node(&mut self, children: impl FnOnce(&mut Depth)) {
        self.open += 1;
        self.most = self.most.max(self.open);
        stack::deeper(self.open, || children(self));
        self.open -= 1;
    }

    pub(crate) fn most(&self) -> usize {
        self.most as usize
    }
}

/// How deep the tree under `program` is, the root of a parse.
pub(crate) fn of(program: &ruby_prism::Node<'_>) -> usize {
    let ruby_prism::Node::ProgramNode { pointer, .. } = program else {
        unreachable!("prism roots every parse at a ProgramNode");
    };
    let mut depth = Depth::default();
    // SAFETY: `pointer` is the root of a tree that lives as long as `program`
    // does, and a node of any type starts with a `pm_node_t`. `visit` is given
    // the `Depth` it expects.
    unsafe { visit(pointer.cast(), (&raw mut depth).cast()) };
    depth.most()
}

/// Count `node` and go down it. The answer, that Prism is not to, is because
/// this has.
///
/// # Safety
///
/// `node` is one of a live tree, and `data` a [`Depth`] nothing else uses.
unsafe extern "C" fn visit(node: *const pm_node_t, data: *mut c_void) -> bool {
    // SAFETY: the caller's promise, which holds for each child as well.
    unsafe {
        (*data.cast::<Depth>()).node(|depth| {
            pm_visit_child_nodes(node, visit, std::ptr::from_mut(depth).cast());
        });
    }
    false
}

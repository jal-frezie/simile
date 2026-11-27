/*******************************************************************************
**** Manipulation module - contains all the high level stuff to do with     ****
**** manipulating models 						    ****
*******************************************************************************/

sicstus_module(submodel, [encapsulate/3, decapsulate/3]).

sicstus_use_module( [ame_gen,m_class,utility,library(lists)] ).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% encapsulate/3 takes a list of nodes and arcs and makes them into a sub-model
% the node name of the new submodel is returned in the second argument
% All the nodes being encapsulated are required to be on the same level in the
% tree - ie with the same parent. If the arcs listed are flows, then it is
% assumed that the flow valve is inside the component

encapsulate(Parent, ListOfThings, NewNode ) :-
	ListOfThings = [], !;
	move_components(Parent, ListOfThings, NewNode).

/* Puts Migrants in new submodel. The list of migrants contains all boxes included
in the boundary, and all flows whose bowties are included. This routine does what
is necessary to break cross-border flows into separate externam and internal parts,
but ignores links other than flows or influences. */

move_components(OldParent, Migrants, California) :-
	member(Migrant, Migrants),
	((Migrant is_part_of OldParent,
	        Migrant is_no_longer_part_of OldParent,
	        Migrant is_also_part_of California,
	        fail);
/* No arcs in migrants any more		    
		Migrant is_connector from Source to Dest,
		(\+ member(Source, Migrants),
			add_section(California, source, in, Migrant, Dest, Source),
			fail;
		\+ member(Dest, Migrants),
			add_section(California, sink, in, Migrant, Source, Dest),
			fail);
*/
         member(DoingInfs, [false, true]),
	    ((Arc is_connector from Migrant to End,
	            Fix = sink;
	        Arc is_connector from End to Migrant,
	      Fix = source),
             (DoingInfs -> find_type(Arc, influence); \+ find_type(Arc, influence)),
		\+ member(End, Migrants),
%		\+ member(Arc, Migrants),
		\+ (Arc has_type influence,
		       make_branch(Arc, California)),
		((Stowaway is_part_of Arc,
		member(Stowaway, Migrants)) -> % bowtie was bagged
		    Keep = in;
		  Keep = out),
		add_section(California, Fix, Keep, Arc, Migrant, End, _NewSect),
		fail));
	true.

make_branch(Arc, California) :-
	initiates(Arc, DeepSource),
	initiates(CompleteArc, DeepSource),
	m_update><continues_from(CompleteArc, California),
	CompleteArc has_type influence,
	California has_link_equivalences Equivs,
	member(InnerArc-CompleteArc, Equivs),
	CompleteArc is_connector from Junction to _,
	(m_update><continues_from(Arc, OldBorder), !,
	    OldBorder has_link_equivalences OBEquivs,
	    select(_-Arc, OBEquivs, OBRest),
	    OldBorder has_changed_link_equivalences OBRest;
	true),
	Arc has_changed_termination start from _OldStart to Junction,
	California has_changed_link_equivalences
	        [InnerArc-Arc | Equivs].

add_null_value_if_needed(Arc) :-
	find_base(Arc, Base),
	implicit_function(Base, BaseFn),
	(BaseFn has_class_refinement value of _Val, !;
	    BaseFn has_new_class_refinement value of '').
	
add_section(California, Direction, Keep, Flow, NearEnd, FarEnd, NewFlow) :-
	/* If a flow has multiple sections the bowtie is drawn on the one
	whose implicit function has a value, except if none have in which case
	it goes on the section at the source end. If dividing a flow with no
	values we need to add one to the section that currently has the bowtie
	in case that bowtie is not on the new source section
	(typical ghastly hack) */
	find_type(Flow, Type),
	(Type is_class_of_sort has_bowtie,
	    find_base(Flow, Base),
	    implicit_function(Base, BaseFn),
	    \+ BaseFn has_class_refinement value of _Val, !,
	    BaseFn has_new_class_refinement value of '';
	true),

	m_update><make_border_node(Type, California, NewNode),
	((Direction = sink, Keep = out; Direction = source, Keep = in) ->
		EndToChange = start;
		EndToChange = finish),
	(Keep = in ->
		OldEnd = FarEnd,
		ChangedEnd = NewNode,
		NewEnd = California;
		OldEnd = NearEnd,
		NewEnd = NewNode,
		ChangedEnd = California),
	Flow has_changed_termination EndToChange from OldEnd to ChangedEnd,

	(EndToChange = finish ->
	    NewFlow is_new_connector from NewEnd to OldEnd,
	    switch_finish_equivalences(Flow, NewFlow),
	    NewFlow now_follows Flow;
	 NewFlow is_new_connector from OldEnd to NewEnd,
	    switch_start_equivalences(Flow, NewFlow),
	    Flow now_follows NewFlow),
	copy_local_attributes(Flow, NewFlow),
	change_references(OldEnd, Flow, NewFlow),
	m_update><add_implicit_function(NewFlow, _).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% decapsulate/2 does the opposite of the above, but only returns a list of 
% nodes. The new arcs have the attributes of both the arcs they replace, with
% those ffrom the one nearest the destination taking precedence. Input/output
% and source/sink nodes are thrown away, even if they were visible.

decapsulate(Node, Contents, ToReroute) :-
	(Node has_link_equivalences Equivs, !;
	    Equivs = []),
	(setof(OutputLink, is_output_link(Node, Equivs, OutputLink),
	      OutputLinks), !;
	OutputLinks = []),
	Parent has_part Node,
	extract_nodes(Node, Parent, Contents),
	make_link_spec(Node, Equivs, NewLinks),
	append(NewLinks, OutputLinks, ToReroute).

is_output_link(Submodel, Equivs, Link) :-
	Link draws_inside Submodel,
	Link is_connector from _ to Unseen,
	\+ find_type(Unseen, function),
	\+ appears(Unseen),
	\+ member(Link-_, Equivs).

/* make_link_spec/3: This flashy procedure is needed to cover the case where a
single internal link is equivalent to a different external one at each end */	

make_link_spec(_, [], []).

make_link_spec(Submodel, Equivs, [Link | NewLinks]) :-
	select(Start-Link, Equivs, Others),
		Dead = [Start], !,

	% change for v6: rather than deleting and re-creating, make the
	% following section start from the origin...
	(Start is_connector from Origin to StdPt,
	    Link is_connector from MidPt to Destination, !,
	    Link has_changed_termination start from MidPt to Origin,
	    % Link is_new_connector from Origin to Destination,
	    % copy_local_attributes(Finish, Link),
	    copy_start_equivalences(Start, Link),
	    % switch_finish_equivalences(Finish, Link),
	    change_references(Origin, Start, Link),
	    % change_references(Destination, Finish, Link),
	    Gone = Dead;
	/* keep going if there is a bad equivalence */
	Gone = []),
	
	(member(OldLink, Gone),
	/* Don't kill link if it has other equivalences */
	 \+ member(OldLink-_, Others),
	 (all(ame_gen, find_type, [build([OldLink, Origin, StdPt]),
				   build([relation, submodel, submodel])]),
	  % Link to go is top relation section, move attrs to new top section
	  OldLink has_attribute Attr of Val,
	  (Link has_attribute Attr of _OVal ->
	       Link has_changed_attribute Attr to Val;
	   Link has_new_attribute Attr of Val),
	  fail; true),
	    (Attached is_part_of OldLink,
		Attached is_no_longer_part_of OldLink,
		Attached is_also_part_of Link,
		fail;
	    kill_equivalences(OldLink)),
	    OldLink is_connector from Post1 to Post2,
	    OldLink is_no_longer_connector,
	    (	Cutoff = Post1; Cutoff = Post2),
	    \+ member(Cutoff, [Origin, Submodel, Destination]),
	    \+ _ is_connector from Cutoff to _,
	    m_update><oblitterfry(Cutoff),
	    fail;
	make_link_spec(Submodel, Others, NewLinks),
	    scrap_spare_functions(Link)).

/* scrap_spare_functions/1: This takes care of the implicit functions for flows
that are merged into a single flow if using the system dynamics display mode.
It chooses the first one it finds with a formula, reassigns it to the new link
and obliterates the others, transferring any incoming links to the chosen one. 
Harsh but fair. */

scrap_spare_functions(Link) :-
	Link is_of_sort has_bowtie, state><get_style(sd),
		pick_best_function(Link, Grain),
		(Chaff is_part_of Link,
			\+ Chaff = Grain,
			(_ has_changed_termination _Either from Chaff to Grain,
				fail;
			m_update><oblitterfry(Chaff),
				fail));
	true.

pick_best_function(Flow, Best) :-
	Best is_part_of Flow,
	(Best has_class_refinement value of _;
	\+ (Other is_part_of Flow,
		Other has_class_refinement value of _)),
	!.

extract_nodes(_, _, []).

extract_nodes(Node, Parent, [Child | Rest]) :-
	Child is_no_longer_part_of Node,
	Child is_also_part_of Parent,
	extract_nodes(Node, Parent, Rest).
	
/*	
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% all_same_parent checks that all the nodes in a list of nodes and arcs have
% the same parent and returns its name. It also separates out the nodes and
% arcs, and returns all the arcs connected to the nodes as well as the ones

all_same_parent( [], _, [], [], [] ).
all_same_parent( [Thing|Things], Parent, [Thing|Nodes], InclFlows, NewArcs ) :-
	Thing is_model_class,
	!, % green cut
	Thing is_part_of Parent,
	all_same_parent( Things, Parent, Nodes, InclFlows, Arcs ),
	(setof( Arc, A^B^( member(Thing, [A,B]),
			    Arc is_connector from A to B;
			    member( Arc, Arcs )), NewArcs ), !; NewArcs = []).
all_same_parent( [Thing|Things], Parent, Nodes, [Thing|InclFlows], Arcs ) :-
	Thing is_connector from P1 to _,
	P1 is_part_of Parent,
	all_same_parent( Things, Parent, Nodes, InclFlows, Arcs ).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% add_link_equivalence convenient interface to the ADT to add equivalences
*/
add_link_equivalence( Node, From-To ) :-
	\+ Node has_link_equivalences _Equivs,
	!,
	Node has_new_link_equivalences [From-To].
add_link_equivalence( Node, From-To ) :-
	Node has_link_equivalences Equivs,
	member( From-To, Equivs ),
	!.
add_link_equivalence( Node, Pair ) :-
	Node has_link_equivalences Equivs,
	Node has_changed_link_equivalences [Pair|Equivs].

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
kill_equivalences(Link) :-
	(Link no_longer_follows _Any0; _Any1 no_longer_follows Link),
	fail; true.
	
copy_local_attributes(Arc, NewArc) :-
	Arc has_type Type,
	findall( Attribute-Value,			
		 Arc has_attribute Attribute of Value,	
		 AVPairs ),				
	findall( GAttribute-GValue,			
		 Arc has_graphical_attribute GAttribute of GValue,
		 GAVPairs ),
	NewArc has_new_type Type,
	foreach( Attribute-Value,
		 AVPairs,
		 NewArc has_new_attribute Attribute of Value ),
/* Jasper needs to do this bit - graphical attributes can't just be copied */
	foreach( GAttribute-GValue,
		 GAVPairs,
		 NewArc has_new_graphical_attribute GAttribute of GValue).

/* when deleting a boundary, a link ending on it may be replaced by multiple
links, so keep the start equiv until all new ones are added */
copy_start_equivalences(FromArc, NewArc) :-
	FromArc follows EarlierArc,
	NewArc now_follows EarlierArc,
	fail; true.

switch_start_equivalences(FromArc, NewArc) :-
	FromArc  no_longer_follows EarlierArc,
	NewArc now_follows EarlierArc,
	fail; true.

switch_finish_equivalences(ToArc, NewArc) :-
	LaterArc no_longer_follows ToArc,
	LaterArc now_follows NewArc,
	fail; true.

find_link_node(Node, Parent) :-
	Node has_class submodel, appears(Node), !, Parent = Node;
	find_all_comps(Parent, Node).

swap_all(List, End, Old, New, NewList) :-
	append(Early, [L1-L2 | Late], List),
	(End = finish, Old = L1, Sub = New-L2;
	    End = start, Old = L2, Sub = L1-New), !,
	append(Early, [Sub | Late], MidList),
	swap_all(MidList, End, Old, New, NewList);    
	NewList = List.

change_references(Node, OldLink, NewLink) :-
	NewLink has_type relation,
	Node has_model_refinement references of List, !,
	swap_all_refs(List, OldLink, NewLink, NewList),
	Node has_changed_model_refinement references of NewList;
	true.

swap_all_refs(List, Old, New, NewList) :-
	append(Early, [Ref | Late], List),
	Ref =.. [Type, Old],
	member(Type, [local, ancestor]), !,
	Sub =.. [Type, New],
	append(Early, [Sub | Late], MidList),
	swap_all_refs(MidList, Old, New, NewList);    
	NewList = List.


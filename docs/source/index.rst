Welcome to Coyote's documentation!
====================================

**An operating system for FPGAs**
------------------------------------

**Coyote** is a framework that offers operating system abstractions and a variety of shared networking (*RDMA*, *TCP/IP*), memory (*DRAM*, *HBM*)
and accelerator (*GPU*) services for modern heterogeneous platforms with *FPGAs*, targeting data centers and cloud environments. 
Coyote's objective is to facilitate easy and quick deployment of custom applications on modern reconfigurable hardaware, in a distributed and heterogeneous fashion.

.. figure:: cyt_ov.png

.. toctree::
   :hidden:
   :caption: Introduction
   :maxdepth: 2

   intro/introduction
   intro/overview
   intro/features
   intro/quick-start
   intro/v80-notes
   intro/vck5000-notes
   intro/faq
   intro/publications
   intro/release-notes

.. toctree::
   :hidden:
   :caption: Developer guide
   :maxdepth: 2

   developer/index


.. toctree::
   :hidden:
   :caption: API Reference
   :maxdepth: 2

   api/sw
   api/driver
